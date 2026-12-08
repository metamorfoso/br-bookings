require "test_helper"

class Public::LodgeAvailabilityTest < ActiveSupport::TestCase
  TODAY = Date.new(2026, 12, 2)

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
  end

  test "missing dates leave the range empty but still know the bed kinds" do
    page = Public::LodgeAvailability.new(lodge: @lodge, today: TODAY)

    assert page.valid?
    refute page.dates_chosen?
    refute page.ready?
    assert_nil page.start_date
    assert_nil page.end_date
    assert_empty page.nights
    # The selector renders before the dates are chosen, so the kinds and
    # totals are known while the free counts are not.
    assert_equal(
      [ { kind: "bunk", total: 1, free: nil }, { kind: "double", total: 1, free: nil } ],
      page.kinds
    )
    refute page.bookable?
  end

  test "kinds list every active kind, including zero-free ones" do
    held = build_booking(lodge: @lodge, start_date: TODAY, end_date: TODAY + 1)
    BedAssignment.create!(booking: held, bed: @double, night_date: TODAY)

    page = build_page

    assert_equal(
      [ { kind: "bunk", total: 1, free: 1 }, { kind: "double", total: 1, free: 0 } ],
      page.kinds
    )
  end

  test "a closure removes a bed from the free set" do
    LodgeClosure.create!(lodge: @lodge, bed: @bunk, date: TODAY, reason: "maintenance")

    page = build_page

    assert_not_includes page.free_beds, @bunk
    assert_includes page.free_beds, @double
  end

  test "whole lodge is available only when every active bed is free" do
    whole = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: whole, kind: "bunk")
    build_bed(lodge: whole, kind: "double")

    assert build_page(lodge: whole).whole_lodge_available?

    held = build_booking(lodge: whole, start_date: TODAY, end_date: TODAY + 1)
    bed = whole.beds.first
    BedAssignment.create!(booking: held, bed: bed, night_date: TODAY)

    refute build_page(lodge: whole).whole_lodge_available?
  end

  test "the default bed kind is the smallest-capacity free kind" do
    page = build_page

    assert_equal "bunk", page.default_bed_kind
  end

  test "invalid dates are explained and no availability is derived" do
    past = build_page(start_date: (TODAY - 1).iso8601, end_date: TODAY.iso8601)
    reversed = build_page(start_date: TODAY.iso8601, end_date: TODAY.iso8601)
    too_long = build_page(start_date: TODAY.iso8601, end_date: (TODAY + 61).iso8601)
    malformed = build_page(start_date: "not-a-date", end_date: TODAY.iso8601)

    refute past.valid?
    assert_includes past.errors, "Check-in cannot be in the past."

    refute reversed.valid?
    assert_includes reversed.errors, "Check-out must be after check-in."

    refute too_long.valid?
    assert_includes too_long.errors, "Choose a stay of 60 nights or fewer."

    refute malformed.valid?
    assert_includes malformed.errors, "Choose valid check-in and check-out dates."
  end

  test "policy flags follow the effective policy" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: false, allows_whole_target: true)

    page = build_page(lodge: lodge)

    refute page.bed_offered?
    assert page.whole_lodge_offered?
  end

  private

  def build_page(lodge: @lodge, start_date: TODAY.iso8601, end_date: (TODAY + 1).iso8601)
    Public::LodgeAvailability.new(
      lodge: lodge,
      start_date: start_date,
      end_date: end_date,
      today: TODAY
    )
  end
end
