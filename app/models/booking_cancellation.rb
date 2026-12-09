# A separate record capturing the cancellation event (domain §3.11). Not
# just a status on the booking.
#
# `booking_id` is unique: exactly one cancellation row exists per booking,
# permanently. Cancellation reversal does NOT create a second row — it
# appends a BookingEvent instead (domain §3.11 "Reversal semantics").
class BookingCancellation < ApplicationRecord
  enum :reason, {
    guest_requested: 0,
    member_no_longer_traveling: 1,
    admin_cancelled: 2,
    payment_failed: 3,
    double_booking: 4,
    other: 5
  }, prefix: true

  enum :cancelled_by_kind, {
    admin: 0,
    self_service: 1
  }, prefix: true

  belongs_to :booking
  belongs_to :cancelled_by_admin, class_name: "AdminUser", optional: true
  belongs_to :refund_payment, class_name: "Payment", optional: true

  validates :booking_id, uniqueness: true
  validates :cancelled_at, presence: true
  validates :actual_refund_pct, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  validate :explanation_required_for_other
  validate :admin_required_for_admin_cancellation

  # The parsed policy snapshot (domain §6.3).
  def policy_snapshot!
    Snapshots::Guard.call(
      label: "policy_snapshot",
      version: policy_snapshot_version,
      context: { booking_cancellation_id: id, booking_id: booking_id }
    ) do
      Snapshots::CancellationPolicySnapshot.from_h(policy_snapshot, version: policy_snapshot_version)
    end
  end

  private

  # `other` requires an explanation (domain §3.11).
  def explanation_required_for_other
    return unless reason == "other"
    return if explanation.present?

    errors.add(:explanation, "is required when the reason is other")
  end

  def admin_required_for_admin_cancellation
    return unless cancelled_by_kind == "admin"
    return if cancelled_by_admin_id.present?

    errors.add(:cancelled_by_admin, "is required when cancelled by an admin")
  end
end
