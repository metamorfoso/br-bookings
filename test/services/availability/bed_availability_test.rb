require "test_helper"

class Availability::BedAvailabilityTest < ActiveSupport::TestCase
  setup do
    @lodge = build_lodge
    @start = Date.new(2025, 12, 1)
    @end = Date.new(2025, 12, 4)
  end

  def availability(lodge: @lodge, start_date: @start, end_date: @end)
    Availability::BedAvailability.new(lodge: lodge, start_date: start_date, end_date: end_date)
  end

  test "the nights exclude the checkout day" do
    assert_equal [ Date.new(2025, 12, 1), Date.new(2025, 12, 2), Date.new(2025, 12, 3) ],
                 availability.nights
  end

  test "a bed with no assignment or closure is free" do
    bed = build_bed(lodge: @lodge)

    assert availability.free?(bed)
    assert_includes availability.free_beds, bed
  end

  test "an assigned bed is busy on that night only" do
    bed = build_bed(lodge: @lodge)
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: Date.new(2025, 12, 2))

    refute availability.free?(bed)
    assert_equal [ Date.new(2025, 12, 2) ], availability.busy_nights_for(bed)
  end

  test "a bed assigned on one night is not free for the range" do
    bed = build_bed(lodge: @lodge)
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: Date.new(2025, 12, 2))

    refute_includes availability.free_beds, bed
  end

  test "an assignment outside the range does not make the bed busy" do
    bed = build_bed(lodge: @lodge)
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: Date.new(2025, 12, 10))

    assert availability.free?(bed)
  end

  test "a closed bed is busy" do
    bed = build_bed(lodge: @lodge)
    LodgeClosure.create!(lodge: @lodge, bed: bed, date: Date.new(2025, 12, 1), reason: :maintenance)

    refute availability.free?(bed)
    assert_equal [ Date.new(2025, 12, 1) ], availability.busy_nights_for(bed)
  end

  test "a whole-lodge closure closes every bed" do
    bed = build_bed(lodge: @lodge)
    LodgeClosure.create!(lodge: @lodge, bed: nil, date: Date.new(2025, 12, 1), reason: :closed_season)

    refute availability.free?(bed)
    assert_equal [ Date.new(2025, 12, 1) ], availability.busy_nights_for(bed)
  end

  test "a closure on one bed does not close its neighbours" do
    closed = build_bed(lodge: @lodge)
    other = build_bed(lodge: @lodge)
    LodgeClosure.create!(lodge: @lodge, bed: closed, date: Date.new(2025, 12, 1), reason: :admin_block)

    assert availability.free?(other)
    refute availability.free?(closed)
  end

  test "a closure in another lodge does not close this lodge's beds" do
    other_lodge = build_lodge
    bed = build_bed(lodge: @lodge)
    LodgeClosure.create!(lodge: other_lodge, bed: nil, date: Date.new(2025, 12, 1), reason: :closed_season)

    assert availability.free?(bed)
  end

  test "inactive beds are not offered" do
    active = build_bed(lodge: @lodge)
    inactive = build_bed(lodge: @lodge, active: false)

    assert_includes availability.active_beds, active
    refute_includes availability.active_beds, inactive
    refute_includes availability.free_beds, inactive
  end

  test "free counts are reported per kind" do
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "double")

    assert_equal({ "bunk" => 2, "double" => 1 }, availability.free_counts_by_kind)
  end

  test "a busy bed is not counted as free" do
    build_bed(lodge: @lodge, kind: "bunk")
    busy = build_bed(lodge: @lodge, kind: "bunk")
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: busy, night_date: Date.new(2025, 12, 1))

    assert_equal({ "bunk" => 1 }, availability.free_counts_by_kind)
  end
end
