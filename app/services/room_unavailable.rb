# Raised when a specific room cannot be booked: missing, inactive, in
# another lodge, closed, or already held for one of the nights.
class RoomUnavailable < BookingServiceError
  attr_reader :room

  def initialize(room: nil, reason: nil)
    @room = room
    name = room&.name || "That room"
    super(reason || "#{name} is not available for those dates.")
  end
end
