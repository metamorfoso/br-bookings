# Payment seam (architecture/12-payment-confirmation-states.md §5.7).
#
# Every provider call goes through one object, `Payments.provider`. The
# application never references the Stripe SDK outside
# `app/services/payments/providers/stripe.rb`.
module Payments
  PROVIDER_NAMES = %w[stub stripe fake].freeze

  mattr_accessor :provider_override, default: nil

  class << self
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
        Providers::Stub.new unless Rails.env.production?
      when "fake"
        Providers::Fake.new unless Rails.env.production?
      when "stripe"
        Providers::Stripe.new
      end || Providers::Unavailable.new
    end
  end
end
