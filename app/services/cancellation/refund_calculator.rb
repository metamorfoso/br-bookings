module Cancellation
  # Computes the refund from the booking as it stands, without writing
  # anything (domain §3.15, §4.7).
  #
  # The eligibility rule is deliberately strict: only a `confirmed` booking
  # with a succeeded charge has money to refund. A pending booking is
  # cancelled with a zero refund and no Payment; a confirmed booking with
  # no charge is a data-integrity fault, not a 0% policy outcome.
  class RefundCalculator
    NO_RULE_DESCRIPTION =
      "No cancellation policy applies to this booking, so no refund is due.".freeze
    NO_PAYMENT_DESCRIPTION =
      "No payment had been taken for this booking, so no refund is due.".freeze

    attr_reader :booking, :as_of, :actual_refund_pct, :override_reason

    def initialize(booking, as_of: Time.zone.today, actual_refund_pct: nil, override_reason: nil)
      @booking = booking
      @as_of = as_of.to_date
      @actual_refund_pct = actual_refund_pct
      @override_reason = override_reason
    end

    # @return [Cancellation::Refund]
    # @raise [NoChargeToRefund] when a confirmed booking has no charge
    # @raise [RefundOverrideNotPermitted] when a pending booking is overridden
    def call
      resolver = PolicyResolver.new(booking, on: as_of)
      days = resolver.days_until_check_in

      unless booking.confirmed?
        raise RefundOverrideNotPermitted.new(booking: booking) unless actual_refund_pct.nil?

        return no_payment_result(days)
      end

      ensure_charge!

      rule = resolver.call
      computed_pct = Pricing::Amounts.decimal(rule&.refund_percentage || 0)
      actual_pct = actual_refund_pct.nil? ? computed_pct : Pricing::Amounts.decimal(actual_refund_pct)
      computed_amount = amount(computed_pct)
      actual_amount = amount(actual_pct)

      Refund.new(
        booking: booking,
        rule: rule,
        matched_via: resolver.matched_via(rule),
        days_until_check_in: days,
        computed_refund_pct: computed_pct,
        actual_refund_pct: actual_pct,
        computed_refund_amount: computed_amount,
        actual_refund_amount: actual_amount,
        timing: actual_amount.positive? ? :immediate : :nothing,
        explanation: explanation_for(rule),
        override_reason: actual_pct == computed_pct ? nil : override_reason
      )
    end

    private

    def no_payment_result(days)
      Refund.new(
        booking: booking,
        rule: nil,
        matched_via: "not_applicable",
        days_until_check_in: days,
        computed_refund_pct: Pricing::Amounts.decimal(0),
        actual_refund_pct: Pricing::Amounts.decimal(0),
        computed_refund_amount: Pricing::Amounts.decimal(0),
        actual_refund_amount: Pricing::Amounts.decimal(0),
        timing: :no_payment_taken,
        explanation: NO_PAYMENT_DESCRIPTION,
        override_reason: nil
      )
    end

    def ensure_charge!
      return if booking.payments.charges.succeeded.exists?

      raise NoChargeToRefund.new(booking: booking)
    end

    def amount(percentage)
      Pricing::Amounts.round(
        Pricing::Amounts.decimal(booking.total) * percentage / 100
      )
    end

    def explanation_for(rule)
      return NO_RULE_DESCRIPTION if rule.nil?

      rule.description.presence || rule.name
    end
  end
end
