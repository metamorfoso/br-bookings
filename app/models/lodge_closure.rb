# An *exception* row: a date an admin has closed off (domain §3.6).
#
# Availability itself is NOT stored here — it is derived from BedAssignment.
# This table holds only the things that are not bookings. A closure can
# cover the whole lodge (bed_id is nil) or just one bed.
class LodgeClosure < ApplicationRecord
  enum :reason, {
    admin_block: 0,
    maintenance: 1,
    closed_season: 2
  }, prefix: true

  belongs_to :lodge
  belongs_to :bed, optional: true
  belongs_to :room, optional: true
  belongs_to :created_by_admin, class_name: "AdminUser", optional: true

  validates :date, presence: true
  validates :reason, presence: true
  validates :date, uniqueness: { scope: [ :lodge_id, :bed_id, :room_id ] }
  validate :bed_belongs_to_lodge
  validate :room_belongs_to_lodge
  validate :single_target

  scope :for_batch, ->(batch_id) { where(closure_batch_id: batch_id) }

  def whole_lodge?
    bed_id.nil? && room_id.nil?
  end

  def target_kind
    return :whole_lodge if whole_lodge?
    return :room if room_id.present?

    :bed
  end

  private

  def bed_belongs_to_lodge
    return if bed.blank? || lodge.blank?
    return if bed.lodge_id == lodge_id

    errors.add(:bed, "must belong to the lodge")
  end

  def room_belongs_to_lodge
    return if room.blank? || lodge.blank?
    return if room.lodge_id == lodge_id

    errors.add(:room, "must belong to the lodge")
  end

  def single_target
    return unless bed_id.present? && room_id.present?

    errors.add(:base, "A closure can cover a whole lodge, one bed, or one room, not both a bed and a room.")
  end
end
