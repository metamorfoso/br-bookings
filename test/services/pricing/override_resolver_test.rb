require "test_helper"

# Selects and applies PricingOverride rows (domain §3.8, decision D1).
class Pricing::OverrideResolverTest < ActiveSupport::TestCase
  START_DATE = Date.new(2025, 12, 1)
  END_DATE = Date.new(2025, 12, 3)

  setup do
    @lodge = build_bookable_lodge
    build_pricing_table(lodge: @lodge)
    @bed = build_bed(lodge: @lodge, kind: "bunk")
    @beds = [ @bed ]
  end

  test "no matching overrides yields an empty set" do
    assert_empty candidates(member_booking)

    night = nights(member_booking).first

    assert_equal BigDecimal("49.00"), night.final_price
  end

  test "percentage_off applies to the member-discounted price" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)

    night = nights(member_booking).first

    assert_equal BigDecimal("4.90"), night.override_discount_amount
    assert_equal BigDecimal("44.10"), night.final_price
  end

  test "fixed_price replaces the running price" do
    build_pricing_override(lodge: @lodge, effect_type: "fixed_price", effect_value: 50)

    night = nights(member_booking).first

    # A fixed price above the running price records a negative discount.
    assert_equal BigDecimal("-1.00"), night.override_discount_amount
    assert_equal BigDecimal("50.00"), night.final_price
  end

  test "free zeroes the night" do
    build_pricing_override(lodge: @lodge, effect_type: "free", effect_value: nil)

    night = nights(member_booking).first

    assert_equal BigDecimal("49.00"), night.override_discount_amount
    assert_equal BigDecimal("0.00"), night.final_price
  end

  test "an override covering part of the stay applies only to those nights" do
    booking = member_booking(start_date: Date.new(2025, 12, 1), end_date: Date.new(2025, 12, 4))
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 50,
                           date_from: Date.new(2025, 12, 2), date_to: Date.new(2025, 12, 2))

    finals = nights(booking).map(&:final_price)

    assert_equal [ BigDecimal("49.00"), BigDecimal("24.50"), BigDecimal("49.00") ], finals
  end

  test "an override wholly outside the stay is ignored" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 50,
                           date_from: Date.new(2025, 12, 10), date_to: Date.new(2025, 12, 11))

    assert_empty candidates(member_booking)
    assert_equal BigDecimal("49.00"), nights(member_booking).first.final_price
  end

  test "a price-basis filter matching the basis applies" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_price_bases: [ "bed" ])

    assert_equal BigDecimal("44.10"), nights(member_booking).first.final_price
  end

  test "a price-basis filter excluding the basis does not apply" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_price_bases: [ "lodge" ])

    assert_empty candidates(member_booking)
    assert_equal BigDecimal("49.00"), nights(member_booking).first.final_price
  end

  test "a null price-basis filter applies to both bases" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)

    assert_equal BigDecimal("44.10"), nights(member_booking).first.final_price

    Policy.find_by!(target_kind: "lodge", target_id: @lodge.id).update!(allows_whole_target: true)
    lodge_booking = build_booking(lodge: @lodge, booking_kind: "lodge", start_date: START_DATE,
                                  end_date: END_DATE, is_member_booking: true,
                                  member_work_party_credits: 6, party_size: 1)
    lodge_night = Pricing::Calculator.new(lodge_booking, beds: @beds + [ build_bed(lodge: @lodge, kind: "double") ]).call.nights.first

    assert_equal BigDecimal("42.00"), lodge_night.override_discount_amount
  end

  test "a member-tier filter matching the member applies" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_member_tiers: [ "RM60" ])

    assert_equal BigDecimal("44.10"), nights(member_booking).first.final_price
  end

  test "a member-tier filter never applies to a guest" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_member_tiers: [ "RM60" ])
    guest = member_booking(is_member_booking: false, member_work_party_credits: 6)

    assert_empty candidates(guest)
    assert_equal BigDecimal("70.00"), nights(guest).first.final_price
  end

  test "a null member-tier filter applies to guests" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)
    guest = member_booking(is_member_booking: false, member_work_party_credits: 6)

    assert_equal BigDecimal("63.00"), nights(guest).first.final_price
  end

  test "priority controls the stacking order" do
    build_pricing_override(lodge: @lodge, name: "fixed first", effect_type: "fixed_price",
                           effect_value: 40, priority: 10)
    build_pricing_override(lodge: @lodge, name: "ten percent second", effect_type: "percentage_off",
                           effect_value: 10, priority: 0)

    night = nights(member_booking).first

    # 49 -> fixed 40 -> 10% off = 36. Reversed, the fixed price would win at 40.
    assert_equal BigDecimal("36.00"), night.final_price
  end

  test "a priority tie is broken by lodge scope over type scope" do
    type = build_accommodation_type(code: "self_catered")
    build_pricing_override(lodge: @lodge, name: "lodge fixed", effect_type: "fixed_price", effect_value: 40)
    build_pricing_override(accommodation_type: type, name: "type fixed", effect_type: "fixed_price",
                           effect_value: 30)
    booking = member_booking(accommodation_type: type)

    night = nights(booking).first

    # Lodge scope applies first, then the type scope: 49 -> 40 -> 30.
    assert_equal BigDecimal("30.00"), night.final_price
  end

  test "a full tie is broken by the most recently created" do
    build_pricing_override(lodge: @lodge, name: "older", effect_type: "fixed_price",
                           effect_value: 40, created_at: 2.days.ago)
    build_pricing_override(lodge: @lodge, name: "newer", effect_type: "fixed_price",
                           effect_value: 45, created_at: 1.day.ago)

    night = nights(member_booking).first

    # Newer is applied first (45), older second (40).
    assert_equal BigDecimal("40.00"), night.final_price
  end

  test "an inactive override is ignored" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 100, active: false)

    assert_empty candidates(member_booking)
    assert_equal BigDecimal("49.00"), nights(member_booking).first.final_price
  end

  private

  def member_booking(**attributes)
    build_booking(
      lodge: @lodge,
      start_date: START_DATE,
      end_date: END_DATE,
      is_member_booking: true,
      member_work_party_credits: 6,
      **attributes
    )
  end

  def candidates(booking)
    tier = Pricing::DiscountResolver.new(booking).call
    Pricing::OverrideResolver.new(booking, tier: tier).candidates
  end

  def nights(booking)
    Pricing::Calculator.new(booking, beds: @beds).call.nights
  end
end
