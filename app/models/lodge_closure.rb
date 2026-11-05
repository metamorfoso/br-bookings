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

  validates :date, presence: true
  validates :date, uniqueness: { scope: [ :lodge_id, :bed_id ] }
  validate :bed_belongs_to_lodge

  private

  def bed_belongs_to_lodge
    return if bed.blank? || lodge.blank?
    return if bed.lodge_id == lodge_id

    errors.add(:bed, "must belong to the lodge")
  end
end
