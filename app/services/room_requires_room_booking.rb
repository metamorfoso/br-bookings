# A room was selected for a booking kind that does not take one.
class RoomRequiresRoomBooking < BookingServiceError
  def initialize(lodge: nil, booking_kind: nil)
    super("Only a room booking can select a room (got #{booking_kind.inspect}).")
  end
end
