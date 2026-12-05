module Payments
  # The page projection (architecture/12-payment-confirmation-states.md §6).
  #
  # A pure function of the attempt, the booking row, and one transient input:
  # the retrieve error from the current request. First match wins. `invalid`
  # is the 404 result, not a page.
  class ReturnStatus
    STATES = %i[
      invalid confirmed finished capture_pending refunded paid_unapplied
      cancelled payment_failed expired provider_unavailable processing
      not_completed unknown
    ].freeze

    def initialize(attempt, booking: nil, retrieve_error: false)
      @attempt = attempt
      @booking = booking || attempt&.booking
      @retrieve_error = retrieve_error
    end

    attr_reader :attempt, :booking

    def state
      @state ||= resolve
    end

    def status
      state.to_s
    end

    def copy
      reference = booking&.reference

      case state
      when :confirmed
        "Your booking is confirmed."
      when :finished
        "This booking is complete."
      when :capture_pending
        "Payment received. Confirming your booking..."
      when :refunded
        "Your payment was refunded."
      when :paid_unapplied
        "We received your payment but could not apply it. " \
          "Contact the club with reference #{reference}."
      when :cancelled
        "This booking was cancelled."
      when :payment_failed
        "Payment did not complete. You can try again or contact the club."
      when :expired
        "This hold has expired. Start again to book these dates."
      when :provider_unavailable
        "We cannot check your payment right now. Please retry."
      when :processing
        "Payment processing. This can take longer."
      when :not_completed
        "Payment not completed. You can try again."
      when :unknown
        "We could not determine the status of this payment. Please contact the club."
      else
        ""
      end
    end

    def reference
      booking&.reference
    end

    def confirmable?
      booking.present? &&
        booking.pending_payment? &&
        booking.pending_expires_at.present? &&
        booking.pending_expires_at > Time.current
    end

    def paid?
      attempt&.paid? || false
    end

    private

    def resolve
      return :invalid if attempt.nil? || booking.nil?
      return :confirmed if booking.confirmed?
      return :finished if booking.completed?

      if paid?
        return :capture_pending if attempt.application_pending? && confirmable?
        return :refunded if attempt.application_reversed?

        return :paid_unapplied if attempt.application_pending? || attempt.application_unapplied?
      end

      return :cancelled if booking.cancelled?
      return :payment_failed if attempt.outcome_failed?
      return :expired if expired?
      return :provider_unavailable if @retrieve_error && attempt.outcome_pending?
      return :processing if attempt.provider_status_complete? && attempt.payment_status_unpaid? && attempt.outcome_pending?
      return :not_completed if attempt.provider_status_open? && attempt.payment_status_unpaid?

      :unknown
    end

    def expired?
      return true if attempt.outcome_expired?
      return true if booking.abandoned?

      !paid? && hold_lapsed?
    end

    def hold_lapsed?
      booking.pending_expires_at.present? && booking.pending_expires_at <= Time.current
    end
  end
end
