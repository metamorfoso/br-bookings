# What was asked for: one row per bed kind in the booking's request, with
# how many beds of that kind were wanted (domain §3.9a, §11.21).
#
# The rows are the parts of a single request, not independent facts about
# the world — they are written together in one transaction. The allocation
# they describe is recorded separately, in BedAssignment rows, which are
# the authority on occupancy (domain §3.10).
class BookingBedRequest < ApplicationRecord
  belongs_to :booking

  validates :bed_kind, inclusion: { in: Bed::KINDS }
  validates :bed_count, numericality: { greater_than: 0 }
  validates :bed_count, numericality: { only_integer: true }
  validates :bed_kind, uniqueness: { scope: :booking_id }
end
