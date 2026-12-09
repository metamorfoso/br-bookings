# Payment seam (architecture/12-payment-confirmation-states.md §5.7).
#
# Every provider call goes through one object, `Payments.provider`. The
# application never references the Stripe SDK outside
# `app/services/payments/providers/stripe.rb`.
module Payments
  PROVIDER_NAMES = %w[stub stripe fake].freeze

  # A provider Checkout Session cannot expire sooner than 30 minutes after
  # creation, so a hold with less than this left cannot start a new one.
  MINIMUM_SESSION_WINDOW = 30.minutes

  mattr_accessor :provider_override, default: nil

  class << self
    # How long a booking may sit in `pending_payment` before the sweep
    # abandons it. A hosted card session gets the 32-minute window; a bank
    # transfer gets days (architecture/13 section 5.3).
    def pending_hold_window
      manual? ? Booking::MANUAL_PAYMENT_WINDOW : Booking::PENDING_HOLD_WINDOW
    end

    # True when payment is not configured, so the club confirms money by
    # hand. The stub is still an online flow, so it keeps the card window.
    def manual?
      provider.is_a?(Providers::Unavailable) || provider_name == "manual"
    end

    # True while the booking can still start a fresh provider session.
    def session_window_open?(booking)
      booking.pending_payment? &&
        booking.pending_expires_at.present? &&
        booking.pending_expires_at >= MINIMUM_SESSION_WINDOW.from_now
    end
    # The configured provider. `PAYMENT_PROCESSOR` names the adapter; the
    # default "manual" means payment is not configured.
    #
    # @return [Payments::Providers::*]
    def provider
      provider_override || providers[provider_name] ||= build_provider(provider_name)
    end

    def provider_name
      ENV.fetch("PAYMENT_PROCESSOR", "manual")
    end

    # Replaces the provider for the duration of the block and restores the
    # previous value. Tests use this one seam; controllers and jobs read the
    # same reader.
    def with_provider(value)
      previous = provider_override
      self.provider_override = value
      yield
    ensure
      self.provider_override = previous
    end

    def reset_provider!
      self.provider_override = nil
      @providers = nil
    end

    def configured?
      !provider.is_a?(Providers::Unavailable)
    end

    # The local checkout page exists only for the stub and the fake. The
    # Stripe adapter does not implement `complete_session`.
    def local_checkout?
      provider.is_a?(Providers::Stub) || provider.is_a?(Providers::Fake)
    end

    private

    def providers
      @providers ||= {}
    end

    def build_provider(name)
      case name
      when "stub"
        # Allowed in production until Stripe is configured. The stub keeps
        # sessions in process memory, so run one Puma process (the default).
        Providers::Stub.new
      when "fake"
        Providers::Fake.new unless Rails.env.production?
      when "stripe"
        Providers::Stripe.new
      end || Providers::Unavailable.new
    end
  end
end
