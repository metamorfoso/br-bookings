require "test_helper"

class Admin::AvailabilityGridTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
    @bunk_one = build_bed(lodge: @lodge, kind: "bunk", label: "Bunk 1")
    @bunk_two = build_bed(lodge: @lodge, kind: "bunk", label: "Bunk 2")
    @double = build_bed(lodge: @lodge, kind: "double", label: "Double")
    @date = Date.current.beginning_of_month + 5
    @grid = Admin::AvailabilityGrid.new(lodge: @lodge, month: @date)
  end

  test "counts free beds by kind after assignments and closures" do
    booking = build_submitted_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: @bunk_one, night_date: @date)
    LodgeClosure.create!(lodge: @lodge, bed: @bunk_two, date: @date, reason: :maintenance)

    day = @grid.days.find { |row| row.date == @date }

    assert_equal 0, day.free_by_kind.fetch("bunk")
    assert_equal 1, day.free_by_kind.fetch("double")
    assert_equal 1, day.held
    assert_equal 1, day.closed
    assert_not day.conflict
  end

  test "a whole-lodge closure closes every bed" do
    LodgeClosure.create!(lodge: @lodge, bed: nil, date: @date, reason: :closed_season)

    day = @grid.days.find { |row| row.date == @date }

    assert day.whole_lodge_closed
    assert_equal 0, day.free_total
  end

  test "flags a bed that is both assigned and closed" do
    booking = build_submitted_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: @bunk_one, night_date: @date)
    LodgeClosure.create!(lodge: @lodge, bed: @bunk_one, date: @date, reason: :maintenance)

    day = @grid.days.find { |row| row.date == @date }

    assert day.conflict
  end
end
