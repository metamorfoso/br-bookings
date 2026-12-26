# The occupancy record for a bookable room: which room is taken by which
# booking on which night. Parallel to BedAssignment.
class RoomAssignment < ApplicationRecord
  belongs_to :booking
  belongs_to :room
  has_one :lodge, through: :room

  validates :night_date, presence: true
  validates :room_id, uniqueness: { scope: :night_date }
end
