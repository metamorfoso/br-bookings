# A room booking was submitted without a room that belongs to the lodge.
class RoomRequired < BookingServiceError
  def initialize(lodge: nil, room: nil)
    @lodge = lodge
    @room = room
    super(room.present? ? "#{room.name} does not belong to #{lodge&.name}." : "Choose a room to book.")
  end
end
