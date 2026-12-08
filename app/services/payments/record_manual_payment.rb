module Payments
  # Records a bank transfer or other offline payment and confirms the
  # booking (architecture/13 section 5.2). This is the only ledger writer
  # for manual money, and it is idempotent on the applied charge.
  #
  # It does not create a CheckoutAttempt. Attempts are provider
  # reconciliation records; a bank transfer has no provider session.
  class RecordManualPayment
    def initialize(booking, admin:, amount: nil, received_on: nil, bank_reference: nil)
      @booking = booking
      @admin = admin
      @amount = amount
      @received_on = received_on
      @bank_reference = bank_reference
    end

    attr_reader :booking, :admin, :amount, :received_on, :bank_reference

    # @return [Payment] the applied charge
    def call
      payment = nil

      booking.with_lock do
        booking.reload
        existing = booking.applied_charge

        if existing
          if amount.present? && Pricing::Amounts.round(amount) != Pricing::Amounts.round(existing.amount)
            raise AmountMismatch.new(booking: booking, amount: amount)
          end

          payment = existing
          next
        end

        raise NotPayable.new(booking: booking) unless booking.pending_payment?
        raise HoldExpired.new(booking: booking) if hold_lapsed?
        raise InvalidAmount.new(booking: booking) unless booking.total.positive?

        if amount.present? && Pricing::Amounts.round(amount) != Pricing::Amounts.round(booking.total)
          raise AmountMismatch.new(booking: booking, amount: amount)
        end

        payment = create_charge!
        confirm!(payment)
      end

      payment
    end

    private

    def hold_lapsed?
      booking.pending_expires_at.blank? || booking.pending_expires_at <= Time.current
    end

    def create_charge!
      Payment.create!(
        booking: booking,
        kind: :charge,
        status: :succeeded,
        processor: :manual,
        amount: booking.total,
        currency: booking.currency,
        external_id: bank_reference.presence,
        applied_at: Time.current,
        processed_at: Time.current,
        raw_response: {
          "manual" => true,
          "recorded_by_admin_id" => admin.id,
          "received_on" => (received_on.presence || Time.zone.today).to_s
        }
      )
    end

    def confirm!(payment)
      booking.with_audit_actor(kind: "admin", identifier: admin.id) do
        booking.record_event(
          :payment_succeeded,
          diff: {
            "payment_id" => { "new" => payment.id },
            "amount" => { "new" => Pricing::Amounts.format(payment.amount) },
            "external_id" => { "new" => payment.external_id }
          }
        )
        booking.confirm! unless booking.confirmed?
      end
    end
  end
end
