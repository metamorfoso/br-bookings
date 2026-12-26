# Releases a booking's bed hold (domain §4.4).
#
# The hold is the same kind of row as a confirmed booking's assignment,
# so there is no separate "pending" state to keep in sync. Releasing the
# hold means deleting the rows:
#
# | Transition | Effect on `BedAssignment` |
# |---|---|
# | `draft → pending_payment` | rows written — beds held |
# | `draft → pending_admin_approval` | rows written — beds held |
# | any → `cancelled` | rows deleted — beds released |
# | `pending_payment → abandoned` | rows deleted — beds released |
# | `pending_payment → confirmed` | rows retained |
# | `pending_admin_approval → cancelled` (declined) | rows deleted — beds released |
#
# The release is recorded as a `beds_released` audit event, so the trail
# shows that the beds came back rather than only that the booking moved.
class BedRelease
  # @param booking [Booking] the booking whose hold is being released
  def initialize(booking)
    @booking = booking
  end

  attr_reader :booking

  # Releases the hold.
  #
  # @return [Integer] the number of assignment rows deleted
  def call
    released_beds = booking.bed_assignments.delete_all
    released_rooms = booking.room_assignments.delete_all

    booking.record_event(:beds_released) if released_beds.positive?
    booking.record_event(:rooms_released) if released_rooms.positive?

    released_beds + released_rooms
  end
end
