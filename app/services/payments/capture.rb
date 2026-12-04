module Payments
  # The single payment seam (§7, D1).
  #
  # A processor is asked for a result *before* the booking row lock is
  # taken. The stub has no I/O; a future provider performs its external
  # capture or returns a webhook result and then the same recording path
  # runs. Everything that writes money, audit events, or state happens
  # inside `Booking#with_lock`, so the hold sweep and a payment cannot both
  # win (D10, §13).
  class Capture
    attr_reader :booking, :processor, :actor

    # @param booking [Booking]
    # @param processor [#call] returns a `Payments::Result`
    # @param actor [AdminUser, nil] an admin capture is attributed to the
    #   admin; nil keeps the booking's default guest/member actor
    def initialize(booking, processor: StubProcessor.new, actor: nil)
      @booking = booking
      @processor = processor
      @actor = actor
    end

    # @return [Payment] the one succeeded charge
    # @raise [Payments::ServiceError]
    def call
      existing = booking.succeeded_charge
      return existing if existing

      result = processor.call(booking)

      payment = nil
      booking.with_lock do
        booking.reload
        payment = existing_succeeded_charge
        next if payment

        guard_payable!
        guard_hold!
        guard_amount!
        raise AlreadyCharged.new(booking: booking) if existing_succeeded_charge
        raise NotPayable.new(booking: booking) unless result.succeeded?

        with_actor_audit do
          payment = create_charge!(result)
          record_payment_event!(payment)
          booking.confirm!
        end
      end

      payment
    end

    private

    # Query rather than the association cache, so a charge written by a
    # competing transaction after `reload` is still seen.
    def existing_succeeded_charge
      booking.payments.charges.succeeded.order(:created_at, :id).first
    end

    def guard_payable!
      return if booking.pending_payment?

      raise NotPayable.new(booking: booking)
    end

    def guard_hold!
      expires_at = booking.pending_expires_at
      return if expires_at.nil? || expires_at > Time.current

      raise HoldExpired.new(booking: booking)
    end

    def guard_amount!
      return if booking.total.positive?

      raise InvalidAmount.new(booking: booking)
    end

    def create_charge!(result)
      Payment.create!(
        booking: booking,
        kind: :charge,
        status: :succeeded,
        processor: result.processor,
        amount: booking.total,
        currency: booking.currency,
        external_id: result.external_id,
        stub_reason: result.stub_reason,
        raw_response: result.raw_response,
        processed_at: Time.current
      )
    rescue ActiveRecord::RecordNotUnique
      # The partial unique index is the last line of defence (§8). The
      # transaction is already aborted, so the caller sees a domain error
      # rather than a raw constraint violation.
      raise AlreadyCharged.new(booking: booking)
    end

    def record_payment_event!(payment)
      booking.record_event(
        :payment_succeeded,
        diff: {
          "payment_id" => { "new" => payment.id },
          "amount" => { "new" => Pricing::Amounts.format(payment.amount) },
          "external_id" => { "new" => payment.external_id }
        }
      )
    end

    def with_actor_audit(&block)
      if actor.is_a?(AdminUser)
        booking.with_audit_actor(kind: "admin", identifier: actor.id, &block)
      else
        block.call
      end
    end
  end
end
