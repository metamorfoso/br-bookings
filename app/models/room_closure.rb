# An *exception* row: a date an admin has closed off, or priced differently
# (domain §3.6).
#
# Availability itself is NOT stored here — it is derived from BedAssignment.
# This table holds only the things that are not bookings.
class RoomClosure < ApplicationRecord
  enum :reason, {
    admin_block: 0,
    maintenance: 1,
    closed_season: 2
  }, prefix: true

  belongs_to :room

  validates :date, presence: true
  validates :date, uniqueness: { scope: :room_id }
  validates :custom_price_per_night, numericality: { greater_than_or_equal_to: 0 },
                                      allow_nil: true
end
