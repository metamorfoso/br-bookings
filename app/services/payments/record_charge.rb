module Payments
  # Writes the one charge a paid attempt produces
  # (architecture/12-payment-confirmation-states.md §5.4, §5.5).
  #
  # The row exists whether or not the booking accepted it. An unapplied charge
  # keeps `status = succeeded` because the provider really took the money;
  # `applied_at` is what marks the charge that confirmed a booking.
  class RecordCharge
    def initialize(attempt)
      @attempt = attempt
    end

    attr_reader :attempt

    # @return [Payment]
    def call
      existing = Payment.find_by(checkout_attempt_id: attempt.id)
      return existing if existing

      Payment.create!(
        booking: attempt.booking,
        checkout_attempt: attempt,
        kind: :charge,
        status: :succeeded,
        processor: processor,
        amount: charge_amount,
        currency: attempt.provider_currency.presence || attempt.booking.currency,
        external_id: attempt.payment_intent_id.presence || attempt.session_id,
        raw_response: {
          "checkout_attempt_id" => attempt.id,
          "session_id" => attempt.session_id,
          "payment_intent_id" => attempt.payment_intent_id
        },
        processed_at: Time.current
      )
    rescue ActiveRecord::RecordNotUnique
      Payment.find_by!(checkout_attempt_id: attempt.id)
    end

    private

    def processor
      attempt.provider_stripe? ? :stripe : :stub
    end

    # What the provider actually took, in major units. Falling back to the
    # booking total covers a provider snapshot that omitted `amount_total`.
    def charge_amount
      return attempt.booking.total if attempt.provider_amount.nil?

      BigDecimal(attempt.provider_amount.to_s) / 100
    end
  end
end
