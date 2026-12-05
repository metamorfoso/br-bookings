# Abandons `pending_payment` holds whose payment window has lapsed (domain
# §4.4, decision D11 in architecture/08-booking-creation-plan.md).
#
# A hold is a real allocation: the beds are written as `BedAssignment` rows
# when the booking leaves draft. When the window passes without payment the
# booking is abandoned and `BookingReleaser` deletes those rows, so the
# beds come back for someone else.
#
# ## Per-booking lock
#
# The sweep selects candidates by scope, then takes each booking's row lock
# and re-checks the state and expiry inside it. The re-check makes a second
# sweep a no-op and makes concurrent runs safe; `pending_admin_approval`
# never has an expiry, and a `nil` expiry is never abandoned.
#
# `BookingReleaser` wraps its own transaction; nesting is harmless and keeps
# the transition and the release indivisible.
class AbandonStaleHolds
  # @param now [Time] the instant to compare expiries against
  def initialize(now: Time.current)
    @now = now
  end

  attr_reader :now

  # Abandons every lapsed hold.
  #
  # @return [Array<String>] the ids this run abandoned
  def call
    abandoned = []

    Booking.status_pending_payment.where(pending_expires_at: ..now).find_each do |booking|
      booking.with_lock do
        next unless booking.pending_payment?
        next unless booking.pending_expires_at.present? && booking.pending_expires_at <= now

        booking.with_audit_actor(kind: "system", identifier: "abandon_pending_payment") do
          BookingReleaser.new(booking).abandon!
        end

        abandoned << booking.id
      end
    end

    abandoned.each do |booking_id|
      booking = Booking.find_by(id: booking_id)
      Payments::ExpireOpenAttempts.call(booking) if booking
    end

    abandoned
  end
end
