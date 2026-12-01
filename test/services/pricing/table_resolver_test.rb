require "test_helper"

# Selects the PricingTable for a booking (domain §3.6a, §3.7).
class Pricing::TableResolverTest < ActiveSupport::TestCase
  START_DATE = Date.new(2025, 12, 1)

  setup do
    @lodge = build_bookable_lodge
  end

  test "a lodge-scoped table beats an accommodation-type table" do
    type = build_accommodation_type(code: "self_catered")
    lodge_table = build_pricing_table(lodge: @lodge)
    build_pricing_table(accommodation_type: type)
    booking = booking_with(type: type)

    assert_equal lodge_table, table_for(booking)
  end

  test "a newer valid_from beats an older table at the same scope" do
    build_pricing_table(lodge: @lodge, valid_from: Date.new(2025, 1, 1))
    newer = build_pricing_table(lodge: @lodge, valid_from: Date.new(2025, 6, 1))

    assert_equal newer, table_for(booking)
  end

  test "an inactive table is ignored" do
    build_pricing_table(lodge: @lodge, active: false)

    assert_raises(PricingTableNotFound) { table_for(booking) }
  end

  test "a table that is not yet valid is ignored" do
    build_pricing_table(lodge: @lodge, valid_from: Date.new(2026, 1, 1))

    assert_raises(PricingTableNotFound) { table_for(booking) }
  end

  test "an expired table is ignored" do
    build_pricing_table(lodge: @lodge, valid_from: Date.new(2025, 1, 1), valid_to: Date.new(2025, 11, 30))

    assert_raises(PricingTableNotFound) { table_for(booking) }
  end

  test "a table for another lodge or type is not a candidate" do
    build_pricing_table(lodge: build_lodge)
    type = build_accommodation_type(code: "catered")
    build_pricing_table(accommodation_type: type)

    assert_raises(PricingTableNotFound) { table_for(booking) }
  end

  test "a policy pin is used despite a more specific table" do
    type = build_accommodation_type(code: "self_catered")
    pinned = build_pricing_table(lodge: @lodge, name: "Pinned", valid_from: Date.new(2020, 1, 1))
    build_pricing_table(lodge: @lodge, name: "Newer")
    build_pricing_table(accommodation_type: type)

    policy_for(booking_with(type: type)).update!(pricing_table_id: pinned.id)

    assert_equal pinned, table_for(booking_with(type: type))
  end

  test "a policy pin is used even when a scope table would have been chosen" do
    build_pricing_table(lodge: @lodge)
    pinned = build_pricing_table(lodge: build_lodge, name: "Elsewhere")
    policy_for(booking).update!(pricing_table_id: pinned.id)

    assert_equal pinned, table_for(booking)
  end

  test "the most specific table without the basis falls through to the next" do
    type = build_accommodation_type(code: "self_catered")
    build_pricing_table(lodge: @lodge, cells: { "lodge" => { "weekday" => 600 } })
    fallback = build_pricing_table(accommodation_type: type)

    assert_equal fallback, table_for(booking_with(type: type))
  end

  test "fall-through reaches an older lodge table when the newer one lacks the basis" do
    build_pricing_table(lodge: @lodge, valid_from: Date.new(2025, 6, 1),
                        cells: { "lodge" => { "weekday" => 600 } })
    fallback = build_pricing_table(lodge: @lodge, valid_from: Date.new(2020, 1, 1))

    assert_equal fallback, table_for(booking)
  end

  test "no candidate raises PricingTableNotFound" do
    error = assert_raises(PricingTableNotFound) { table_for(booking) }

    assert_match(/price list/, error.message)
  end

  test "a policy pin with no cell for the basis raises PricingCellMissing" do
    pinned = build_pricing_table(lodge: @lodge, cells: { "lodge" => { "weekday" => 600 } })
    policy_for(booking).update!(pricing_table_id: pinned.id)

    assert_raises(PricingCellMissing) { table_for(booking) }
  end

  test "a table with one night type but not the other raises when that night is asked for" do
    build_pricing_table(lodge: @lodge, cells: { "bed" => { "weekday" => 70 } })
    booking = booking(start_date: Date.new(2025, 12, 6), end_date: Date.new(2025, 12, 7))
    bed = build_bed(lodge: @lodge)

    error = assert_raises(PricingCellMissing) do
      Pricing::Calculator.new(booking, beds: [ bed ]).call
    end

    assert_equal "saturday", error.night_type
  end

  test "the start_date decides validity for a stay crossing a boundary" do
    crossing = build_pricing_table(lodge: @lodge, name: "At check-in",
                                   valid_from: Date.new(2025, 1, 1), valid_to: Date.new(2025, 12, 1))
    build_pricing_table(lodge: @lodge, name: "Later", valid_from: Date.new(2025, 12, 2))
    booking = booking(start_date: Date.new(2025, 12, 1), end_date: Date.new(2025, 12, 4))

    assert_equal crossing, table_for(booking)
  end

  test "a booking with no accommodation type matches only lodge-scoped tables" do
    build_pricing_table(accommodation_type: build_accommodation_type(code: "catered"))

    assert_raises(PricingTableNotFound) { table_for(booking) }
  end

  private

  def booking(**attributes)
    build_booking(lodge: @lodge, start_date: START_DATE, end_date: Date.new(2025, 12, 3), **attributes)
  end

  def booking_with(type:)
    booking(accommodation_type: type)
  end

  def policy_for(a_booking)
    a_booking.lodge.effective_policy(a_booking.start_date)
  end

  def table_for(a_booking)
    policy = TargetResolver.new(a_booking).permitted_policy!
    Pricing::TableResolver.new(a_booking, policy: policy).call
  end
end
