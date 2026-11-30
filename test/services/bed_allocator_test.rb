require "test_helper"

class BedAllocatorTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
    @start = Date.new(2025, 12, 1)
    @end = Date.new(2025, 12, 3)
  end

  def allocator_for(booking, lodge: @lodge)
    BedAllocator.new(
      booking: booking,
      availability: Availability::BedAvailability.new(
        lodge: lodge, start_date: booking.start_date, end_date: booking.end_date
      )
    )
  end

  def booking_for(lodge: @lodge, **attributes)
    build_booking(lodge: lodge, **attributes)
  end

  test "it fulfils the exact mix that was requested" do
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "double")

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 2)

    beds = allocator_for(booking).allocate

    assert_equal 3, beds.size
    assert_equal 1, beds.count { |bed| bed.kind == "double" }
    assert_equal 2, beds.count { |bed| bed.kind == "bunk" }
  end

  test "it does not substitute a bed of another kind" do
    build_bed(lodge: @lodge, kind: "double")

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    error = assert_raises(BedRequestUnfulfillable) { allocator_for(booking).allocate }
    assert_equal "bunk", error.bed_kind
    assert_equal 0, error.available_count
  end

  test "it does not sort across kinds" do
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "double")

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 2)

    beds = allocator_for(booking).allocate

    # The double is requested, so a double is allocated — even though the
    # bunks have the smaller capacity. The rule is "within a kind",
    # not across kinds (domain §11.16).
    assert_equal 1, beds.count { |bed| bed.kind == "double" }
  end

  test "it takes the smallest capacity first within a kind" do
    build_bed(lodge: @lodge, kind: "double", capacity: 3)
    small = build_bed(lodge: @lodge, kind: "double", capacity: 2)

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)

    assert_equal [ small ], allocator_for(booking).allocate
  end

  test "the allocation is deterministic when capacities tie" do
    first = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    second = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    expected = [ first, second ].min_by { |bed| [ bed.capacity, bed.id ] }

    assert_equal [ expected ], allocator_for(booking).allocate
  end

  test "it refuses rather than reducing the count" do
    build_bed(lodge: @lodge, kind: "double")

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 2)

    error = assert_raises(BedRequestUnfulfillable) { allocator_for(booking).allocate }
    assert_equal "double", error.bed_kind
    assert_equal 2, error.requested_count
    assert_equal 1, error.available_count
    assert_match(/only 1 double is free/i, error.message)
  end

  test "the refusal explains that nothing was free" do
    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    error = assert_raises(BedRequestUnfulfillable) { allocator_for(booking).allocate }
    assert_match(/no bunk is free/i, error.message)
  end

  test "it refuses when the party is larger than the chosen beds" do
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)

    booking = booking_for(party_size: 2)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    error = assert_raises(PartyTooLarge) { allocator_for(booking).allocate }
    assert_equal 2, error.party_size
    assert_equal 1, error.capacity
  end

  test "it refuses a party of two who asked for one bunk even when a double is free" do
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: @lodge, kind: "double", capacity: 2)

    booking = booking_for(party_size: 2)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    # The check validates the member's own selection, not a choice the
    # system made for them (domain §4.6, §11.16).
    assert_raises(PartyTooLarge) { allocator_for(booking).allocate }
  end

  test "it permits a party smaller than the allocated capacity" do
    build_bed(lodge: @lodge, kind: "double", capacity: 2)

    booking = booking_for(party_size: 1)
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)

    assert_equal 1, allocator_for(booking).allocate.size
  end

  test "it ignores inactive beds" do
    build_bed(lodge: @lodge, kind: "bunk", active: false)

    booking = booking_for
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    assert_raises(BedRequestUnfulfillable) { allocator_for(booking).allocate }
  end

  test "it ignores a bed that is taken on one night of the range" do
    bed = build_bed(lodge: @lodge, kind: "bunk")
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: @start)

    target = booking_for
    build_booking_bed_request(booking: target, bed_kind: "bunk", bed_count: 1)

    assert_raises(BedRequestUnfulfillable) { allocator_for(target).allocate }
  end

  test "it ignores a bed that is closed on one night of the range" do
    bed = build_bed(lodge: @lodge, kind: "bunk")
    LodgeClosure.create!(lodge: @lodge, bed: bed, date: @start, reason: :maintenance)

    target = booking_for
    build_booking_bed_request(booking: target, bed_kind: "bunk", bed_count: 1)

    assert_raises(BedRequestUnfulfillable) { allocator_for(target).allocate }
  end

  test "a whole-lodge booking allocates every active bed" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    build_bed(lodge: lodge, kind: "triple", active: false)

    booking = booking_for(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 3)

    beds = allocator_for(booking, lodge: lodge).allocate

    assert_equal 2, beds.size
    assert_equal [ "bunk", "double" ], beds.map(&:kind).sort
  end

  test "a whole-lodge booking is refused when the party exceeds the lodge capacity" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: lodge, kind: "double", capacity: 2)

    booking = booking_for(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 5)

    error = assert_raises(PartyTooLarge) { allocator_for(booking, lodge: lodge).allocate }
    assert_equal 3, error.capacity
  end

  test "a whole-lodge booking is refused when a bed is closed" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    closed = build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    LodgeClosure.create!(lodge: lodge, bed: closed, date: @start, reason: :maintenance)

    booking = booking_for(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 2)

    error = assert_raises(WholeLodgeUnavailable) { allocator_for(booking, lodge: lodge).allocate }
    assert_equal 2, error.requested_count
    assert_equal 1, error.available_count
  end

  test "a whole-lodge booking is refused when a bed is already held" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")

    other = booking_for(lodge: lodge)
    build_booking_bed_request(booking: other, bed_kind: "bunk", bed_count: 1)
    other_allocator = allocator_for(other, lodge: lodge)
    other_allocator.write_assignments!(other_allocator.allocate)

    booking = booking_for(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 2)

    error = assert_raises(WholeLodgeUnavailable) { allocator_for(booking, lodge: lodge).allocate }
    assert_equal 2, error.requested_count
    assert_equal 1, error.available_count
  end

  test "writing assignments produces one row per bed per night" do
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "bunk")

    booking = booking_for(start_date: @start, end_date: @end)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 2)

    allocator = allocator_for(booking)
    beds = allocator.allocate
    allocator.write_assignments!(beds)

    # Two beds across two nights.
    assert_equal 4, booking.bed_assignments.count
    assert_equal [ @start, Date.new(2025, 12, 2) ], booking.bed_assignments.pluck(:night_date).uniq.sort
  end

  test "writing assignments for no beds writes nothing" do
    booking = booking_for

    assert_empty allocator_for(booking).write_assignments!([])
    assert_equal 0, booking.bed_assignments.count
  end
end
