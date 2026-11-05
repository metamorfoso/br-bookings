# The occupancy record: which bed is taken by which booking on which night
# (domain §3.10). This is the single source of truth for availability.
#
# One row per bed per night. A booking occupying 2 beds for 7 nights writes
# 14 rows. The composite unique index on (bed_id, night_date) is what makes
# double-booking structurally impossible.
class BedAssignment < ApplicationRecord
  belongs_to :booking
  belongs_to :bed
  has_one :lodge, through: :bed

  validates :night_date, presence: true
  validates :bed_id, uniqueness: { scope: :night_date }
end
