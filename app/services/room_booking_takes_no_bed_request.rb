# A room booking can only name the room, not a mix of beds.
class RoomBookingTakesNoBedRequest < BookingServiceError
  def initialize(lodge: nil, booking_kind: nil)
    super("A room booking does not take a bed mix.")
  end
end
