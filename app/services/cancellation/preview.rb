module Cancellation
  # Read-only entry point for the cancellation page (domain §3.15
  # "Booker-facing transparency").
  #
  # It does not lock and does not write. `BookingCanceller` recomputes from
  # scratch under the lock, so a preview is never authoritative.
  class Preview
    CANCELLABLE_STATES = %w[pending_payment pending_admin_approval confirmed].freeze

    attr_reader :booking, :as_of, :actual_refund_pct, :override_reason

    def initialize(booking, as_of: Time.zone.today, actual_refund_pct: nil, override_reason: nil)
      @booking = booking
      @as_of = as_of
      @actual_refund_pct = actual_refund_pct
      @override_reason = override_reason
    end

    # @return [Cancellation::Refund]
    # @raise [CancellationNotAllowed] for draft/completed/abandoned/cancelled
    def call
      unless CANCELLABLE_STATES.include?(booking.status)
        raise CancellationNotAllowed.new(booking: booking)
      end
      if as_of.to_date > booking.start_date
        raise CancellationDeadlinePassed.new(booking: booking)
      end

      RefundCalculator.new(
        booking,
        as_of: as_of,
        actual_refund_pct: actual_refund_pct,
        override_reason: override_reason
      ).call
    end
  end
end
