module Payments
  # Decides whether a paid attempt may change the booking
  # (architecture/12-payment-confirmation-states.md §5.4).
  #
  # Lock order is attempt first, then booking. Only a paid attempt applies.
  # A business rejection is data, not an exception: the charge row exists,
  # `application = unapplied` records why, and an alert fires even if the
  # guest never opens the page.
  class ApplyPaidAttempt
    def initialize(attempt)
      @attempt = attempt
    end

    attr_reader :attempt

    # @return [CheckoutAttempt]
    def call
      return attempt unless attempt.paid?

      attempt.with_lock do
        attempt.reload
        next if attempt.application_applied? || attempt.application_unapplied? || attempt.application_reversed?

        attempt.booking.with_lock do
          attempt.booking.reload
          apply!
        end
      end

      attempt
    end

    private

    def apply!
      charge = RecordCharge.new(attempt).call

      # A wrong amount invalidates every later decision, so it is checked
      # before the booking state.
      return reject!(:amount_mismatch, charge) if amount_mismatch?

      if attempt.booking.confirmed?
        return mark_applied!(charge) if applied_by_this_attempt?
        return reject!(:duplicate, charge)
      end

      return reject!(:cancelled, charge) if attempt.booking.cancelled?
      return reject!(:abandoned, charge) if attempt.booking.abandoned?
      return reject!(:not_payable, charge) unless attempt.booking.pending_payment?

      return reject!(:hold_expired, charge) if hold_lapsed?
      return reject!(:duplicate, charge) if attempt.booking.applied_charge.present?

      mark_applied!(charge)
    end

    def mark_applied!(charge)
      now = Time.current
      charge.update!(applied_at: now)
      attempt.update!(application: :applied, applied_at: now, payment: charge)

      attempt.booking.with_audit_actor(kind: "system", identifier: "payment") do
        record_payment_event!(charge)
        attempt.booking.confirm! unless attempt.booking.confirmed?
      end
    end

    def reject!(reason, charge)
      attempt.update!(application: :unapplied, application_reason: reason, payment: charge)
      Payments::Alert.unapplied(attempt, reason: reason)
      charge
    end

    def applied_by_this_attempt?
      attempt.booking.applied_charge&.checkout_attempt_id == attempt.id
    end

    def hold_lapsed?
      expires_at = attempt.booking.pending_expires_at
      expires_at.present? && expires_at <= Time.current
    end

    def amount_mismatch?
      return false if attempt.provider_amount.nil?

      amount = (BigDecimal(attempt.booking.total.to_s) * 100).round
      currency = attempt.provider_currency.presence

      amount != attempt.provider_amount ||
        (currency.present? && currency.casecmp?(attempt.booking.currency) == false)
    end

    def record_payment_event!(charge)
      attempt.booking.record_event(
        :payment_succeeded,
        diff: {
          "payment_id" => { "new" => charge.id },
          "amount" => { "new" => Pricing::Amounts.format(charge.amount) },
          "external_id" => { "new" => charge.external_id }
        }
      )
    end
  end
end
