# Allocates and writes the inventory a booking occupies: standalone beds
# for a bed booking (and whole-lodge), and rooms for a room booking (and
# whole-lodge). Bed selection keeps the existing kind/mix rule.
class InventoryAllocator
  Allocation = Struct.new(:beds, :rooms, keyword_init: true)

  def initialize(booking:, bed_availability:, room_availability:, resolver: nil)
    @booking = booking
    @bed_availability = bed_availability
    @room_availability = room_availability
    @resolver = resolver || TargetResolver.new(booking)
  end

  attr_reader :booking, :bed_availability, :room_availability, :resolver

  def allocate
    beds = bed_allocator.allocate
    rooms = allocate_rooms
    Allocation.new(beds: beds, rooms: rooms)
  end

  def write_assignments!(allocation)
    rows = []
    (allocation.beds || []).each do |bed|
      bed_availability.nights.each do |night|
        rows << { booking_id: booking.id, bed_id: bed.id, night_date: night }
      end
    end

    room_rows = []
    (allocation.rooms || []).each do |room|
      room_availability.nights.each do |night|
        room_rows << { booking_id: booking.id, room_id: room.id, night_date: night }
      end
    end

    BedAssignment.insert_all!(rows) if rows.any?
    RoomAssignment.insert_all!(room_rows) if room_rows.any?

    booking.bed_assignments.reload if rows.any?
    booking.room_assignments.reload if room_rows.any?
    allocation
  end

  private

  def bed_allocator
    @bed_allocator ||= BedAllocator.new(
      booking: booking,
      availability: bed_availability,
      resolver: resolver
    )
  end

  def allocate_rooms
    rooms = resolver.requested_rooms
    return [] if rooms.empty?

    rooms.each do |room|
      next if room_availability.free?(room)

      if booking.product.whole_lodge?
        raise WholeLodgeUnavailable.new(
          lodge: booking.lodge,
          requested_count: booking.lodge.active_beds.count,
          available_count: 0
        )
      end

      raise RoomUnavailable.new(room: room)
    end

    rooms
  end
end
