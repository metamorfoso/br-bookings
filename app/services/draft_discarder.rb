# Discards a draft booking (decision D1 in
# architecture/07-cancellation-services-plan.md).
#
# A draft is pre-booking form state, not a business record. It is hard
# deleted with one application-log line and no audit row, cancellation
# row, payment, or email. The log is best-effort and expires with normal
# log retention; that is the deliberate trade for a form that never became
# a booking.
#
# ## Race with submit
#
# The discard takes the same lodge advisory lock as `BookingSubmitter`,
# then the booking row lock, and re-checks `draft?`. The submitter re-checks
# after taking the lodge lock, so one side wins cleanly: either the draft
# is gone (and the submitter raises `BookingNotSubmittable`) or the
# booking has left draft (and the discard is refused).
class DraftDiscarder
  attr_reader :booking, :actor

  # @param booking [Booking]
  # @param actor [Symbol, AdminUser] :self_service or the acting admin
  def initialize(booking, actor:)
    @booking = booking
    @actor = actor
  end

  # @return [String] the discarded booking id
  # @raise [DraftNotDiscardable] when the booking is not a clean draft
  def call
    guard_actor!
    id = nil
    lodge_id = booking.lodge_id

    # The lock is transaction-scoped, so it needs a transaction even when this
    # runs outside an outer one (the public form's failure path does).
    Booking.transaction do
      Booking.with_advisory_lock!("lodge:#{lodge_id}", transaction: true) do
        booking.with_lock do
          guard_draft!
          guard_children!
          id = booking.id
          booking.destroy!
        end
      end
    end

    log_discard(id, lodge_id)
    id
  end

  private

  def self_service?
    actor == :self_service
  end

  def admin_actor?
    actor.is_a?(AdminUser)
  end

  def guard_actor!
    return if self_service? || admin_actor?

    raise ArgumentError, "actor must be :self_service or an AdminUser"
  end

  def guard_draft!
    return if booking.draft?

    raise DraftNotDiscardable.new(booking: booking)
  end

  def guard_children!
    raise DraftNotDiscardable.new(booking: booking, relation: "audit events") if booking.booking_events.exists?
    raise DraftNotDiscardable.new(booking: booking, relation: "a pricing snapshot") if booking.pricing_snapshot.present?
    raise DraftNotDiscardable.new(booking: booking, relation: "bed assignments") if booking.bed_assignments.exists?
    raise DraftNotDiscardable.new(booking: booking, relation: "line items") if booking.line_items.exists?
    raise DraftNotDiscardable.new(booking: booking, relation: "payments") if booking.payments.exists?
    raise DraftNotDiscardable.new(booking: booking, relation: "a cancellation record") if booking.booking_cancellation.present?
  end

  def log_discard(id, lodge_id)
    parts = [ "draft_discarded", "booking_id=#{id}", "lodge_id=#{lodge_id}",
              "actor=#{admin_actor? ? 'admin' : 'self_service'}" ]
    parts << "admin_id=#{actor.id}" if admin_actor?

    Rails.logger.info(parts.join(" "))
  end
end
