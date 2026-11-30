require "test_helper"

class TargetResolverTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
  end

  def resolver_for(booking)
    TargetResolver.new(booking)
  end

  test "a bed booking resolves to one group per request row" do
    booking = build_booking(lodge: @lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 2)

    groups = resolver_for(booking).request_groups

    assert_equal 2, groups.size
    assert_equal [ "bunk", "double" ], groups.map(&:bed_kind)
    assert_equal [ 2, 1 ], groups.map(&:bed_count)
  end

  test "a bed booking names no specific beds" do
    booking = build_booking(lodge: @lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "double", bed_count: 1)

    group = resolver_for(booking).request_groups.first

    refute group.whole_lodge?
    assert_nil group.beds
  end

  test "a whole-lodge booking resolves to every active bed" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    build_bed(lodge: lodge, kind: "triple", active: false)

    booking = build_booking(lodge: lodge, booking_kind: "lodge", bed_count: 2)

    group = resolver_for(booking).request_groups.first

    assert group.whole_lodge?
    assert_equal 2, group.bed_count
    assert_equal [ "bunk", "double" ], group.beds.map(&:kind).sort
  end

  test "a whole-lodge booking resolves to no beds when the lodge has none" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    booking = build_booking(lodge: lodge, booking_kind: "lodge", bed_count: 0)

    group = resolver_for(booking).request_groups.first

    assert group.whole_lodge?
    assert_empty group.beds
  end

  test "a bed booking with no request rows is refused" do
    booking = build_booking(lodge: @lodge, booking_kind: "bed", bed_count: 0)

    assert_raises(EmptyBedRequest) { resolver_for(booking).request_groups }
  end

  test "a lodge without a policy cannot be booked" do
    lodge = build_lodge
    booking = build_booking(lodge: lodge, booking_kind: "bed")

    error = assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
    assert_match(/no bookable policy/i, error.message)
  end

  test "an inactive lodge cannot be booked even with an active policy" do
    lodge = build_lodge(active: false)
    build_policy(lodge: lodge, allows_bed_target: true)
    booking = build_booking(lodge: lodge, booking_kind: "bed")

    error = assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
    assert_match(/not currently bookable/i, error.message)
  end

  test "a policy that does not allow bed bookings refuses them" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: false)
    booking = build_booking(lodge: lodge, booking_kind: "bed")

    assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
  end

  test "a policy that does not allow whole-lodge bookings refuses them" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_whole_target: false, allows_bed_target: true)
    booking = build_booking(lodge: lodge, booking_kind: "lodge")

    assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
  end

  test "an inactive policy does not apply" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: true, active: false)
    booking = build_booking(lodge: lodge, booking_kind: "bed")

    assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
  end

  test "a policy that has not started does not apply" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: true, valid_from: Date.new(2030, 1, 1))
    booking = build_booking(lodge: lodge, booking_kind: "bed", start_date: Date.new(2025, 12, 1))

    assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
  end

  test "a policy that has expired does not apply" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: true,
                        valid_from: Date.new(2000, 1, 1), valid_to: Date.new(2025, 1, 1))
    booking = build_booking(lodge: lodge, booking_kind: "bed", start_date: Date.new(2025, 12, 1))

    assert_raises(LodgeNotBookable) { resolver_for(booking).request_groups }
  end

  test "a policy applies on its last valid day" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: true,
                        valid_from: Date.new(2000, 1, 1), valid_to: Date.new(2025, 12, 1))
    booking = build_booking(lodge: lodge, booking_kind: "bed", start_date: Date.new(2025, 12, 1))
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    assert_equal 1, resolver_for(booking).request_groups.size
  end
end
