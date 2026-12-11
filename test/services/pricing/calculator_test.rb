require "test_helper"

# The three-layer calculation and the §6.1 / §6.2 snapshot shapes.
class Pricing::CalculatorTest < ActiveSupport::TestCase
  MONDAY = Date.new(2025, 12, 1)

  setup do
    @lodge = build_bookable_lodge
    @type = build_accommodation_type(code: "self_catered")
    @table = build_pricing_table(lodge: @lodge, name: "Lodge rates")
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    @beds = [ @double, @bunk ]
  end

  test "bed basis multiplies the weekday rate by the bed count" do
    result = calculate(booking)

    assert_equal BigDecimal("140.00"), result.nights.first.base_price
    assert_equal BigDecimal("140.00"), result.nights.first.final_price
    assert_equal "weekday", result.nights.first.night_type
  end

  test "bed basis uses the Saturday rate on Saturday" do
    result = calculate(booking(start_date: Date.new(2025, 12, 6), end_date: Date.new(2025, 12, 7)))

    assert_equal "saturday", result.nights.first.night_type
    assert_equal BigDecimal("160.00"), result.nights.first.base_price
  end

  test "a mixed weekday and Saturday stay prices each night independently" do
    result = calculate(booking(start_date: Date.new(2025, 12, 5), end_date: Date.new(2025, 12, 7)))

    assert_equal %w[weekday saturday], result.nights.map(&:night_type)
    assert_equal [ BigDecimal("140.00"), BigDecimal("160.00") ], result.nights.map(&:base_price)
  end

  test "lodge basis uses the lodge rate, not the rate times beds" do
    result = calculate(lodge_booking)

    assert_equal BigDecimal("600.00"), result.nights.first.base_price
    assert_equal "lodge", result.nights.first.price_basis
    assert_equal "lodge_rate", result.nights.first.base_price_basis
  end

  test "the three layers apply base, then member, then override" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)
    night = calculate(member_booking).nights.first

    assert_equal BigDecimal("140.00"), night.base_price
    assert_equal BigDecimal("42.00"), night.member_discount_amount
    assert_equal BigDecimal("9.80"), night.override_discount_amount
    assert_equal BigDecimal("88.20"), night.final_price
  end

  test "a member discount applies to the base price whatever the basis" do
    result = calculate(lodge_booking(is_member_booking: true, member_work_party_credits: 6))

    assert_equal BigDecimal("600.00"), result.nights.first.base_price
    assert_equal BigDecimal("180.00"), result.nights.first.member_discount_amount
    assert_equal BigDecimal("420.00"), result.nights.first.final_price
  end

  test "the totals are the sums of the nights" do
    booking = member_booking(start_date: Date.new(2025, 12, 5), end_date: Date.new(2025, 12, 7))
    result = calculate(booking)

    assert_equal result.nights.sum(BigDecimal("0"), &:base_price), result.base_price
    assert_equal result.nights.sum(BigDecimal("0"), &:member_discount_amount), result.member_discount_amount
    assert_equal result.nights.sum(BigDecimal("0"), &:final_price), result.total
  end

  test "subtotal minus discount totals equals the total" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)
    result = calculate(member_booking(start_date: Date.new(2025, 12, 5), end_date: Date.new(2025, 12, 7)))

    assert_equal result.total, result.base_price - result.member_discount_amount - result.override_discount_amount
  end

  test "every snapshot amount is a two-decimal string" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)
    snapshot = calculate(member_booking).snapshot

    %w[subtotal member_discount_total override_discount_total total].each do |key|
      assert_match(/\A-?\d+\.\d{2}\z/, snapshot.fetch(key), "#{key} should be a 2-dp string")
    end

    snapshot.fetch("nights").each do |night|
      %w[base_price member_discount_amount override_discount_amount final_price].each do |key|
        assert_match(/\A-?\d+\.\d{2}\z/, night.fetch(key), "night #{key} should be a 2-dp string")
      end
    end
  end

  test "final_price is the per-night end state" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10)
    night = calculate(member_booking).nights.first

    assert_equal night.base_price - night.member_discount_amount - night.override_discount_amount,
                 night.final_price
  end

  test "beds, bed capacities and the occupied count come from the allocation order" do
    snapshot = calculate(booking).snapshot

    assert_equal [ @double.id, @bunk.id ], snapshot.dig("target", "bed_ids")
    assert_equal [ 2, 1 ], snapshot.fetch("bed_capacities")
    assert_equal 2, snapshot.fetch("beds_occupied")
    assert_equal 2, snapshot.fetch("nights").first.fetch("beds")
  end

  test "the target records the kind, label, lodge and beds" do
    snapshot = calculate(booking).snapshot
    target = snapshot.fetch("target")

    assert_equal "bed", target.fetch("kind")
    assert_equal @lodge.id, target.fetch("id")
    assert_equal @lodge.id, target.fetch("lodge_id")
    assert_equal "2 beds at #{@lodge.name}", target.fetch("label")
    assert_equal [ @double.id, @bunk.id ], target.fetch("bed_ids")
  end

  test "base_pricing records the table, scope and policy lookup" do
    priced_booking = booking
    snapshot = calculate(priced_booking).snapshot
    base = snapshot.fetch("base_pricing")
    policy = priced_booking.lodge.effective_policy(priced_booking.start_date)

    assert_equal @table.id, base.fetch("table_id")
    assert_equal @table.name, base.fetch("table_name")
    assert_equal "lodge", base.fetch("scope_kind")
    assert_equal policy.id, base.fetch("policy_id")
    assert_nil base.fetch("policy_pricing_table_id")
  end

  test "matched_cell is exact for a uniform stay and a wildcard for a mixed one" do
    uniform = calculate(booking(start_date: MONDAY, end_date: Date.new(2025, 12, 3))).snapshot
    mixed = calculate(booking(start_date: Date.new(2025, 12, 5), end_date: Date.new(2025, 12, 7))).snapshot

    assert_equal "bed.weekday", uniform.dig("base_pricing", "matched_cell")
    assert_equal "bed.*", mixed.dig("base_pricing", "matched_cell")
  end

  test "member_discount carries the tier fields per claim" do
    snapshot = calculate(member_booking(bed_count: 2)).snapshot
    claim = snapshot.fetch("member_discount").fetch("claims").first
    tier = MemberDiscount.find_by!(code: "RM60")

    assert_equal "RM60", claim.fetch("tier_code")
    assert_equal tier.display_name, claim.fetch("tier_display_name")
    assert_equal tier.description, claim.fetch("tier_description")
    assert_equal 30, claim.fetch("percentage")
    assert_equal tier.id, claim.fetch("rule_id")
    assert claim.fetch("rule_was_default")
    assert_equal 6, claim.fetch("credits")
    assert_equal 2, claim.fetch("beds")
  end

  test "overrides_applied aggregates an override across the nights it hits" do
    build_pricing_override(lodge: @lodge, name: "Five off", effect_type: "percentage_off",
                           effect_value: 5)
    snapshot = calculate(member_booking(start_date: Date.new(2025, 12, 1),
                                        end_date: Date.new(2025, 12, 3))).snapshot
    applied = snapshot.fetch("overrides_applied")

    assert_equal 1, applied.size
    assert_equal "Five off", applied.first.fetch("name")
    assert_equal "percentage_off", applied.first.fetch("effect_type")
    assert_equal 5.0, applied.first.fetch("effect_value")
    # 140 × 70% = 98, 5% of 98 = 4.90 per night.
    assert_equal "9.80", applied.first.fetch("computed_discount")
  end

  test "the snapshot currency comes from the booking" do
    snapshot = calculate(booking(currency: "AUD")).snapshot

    assert_equal "AUD", snapshot.fetch("currency")
  end

  test "a non-exact percentage rounds half-up at each night" do
    @table.update!(cells: { "bed" => { "weekday" => 79.0, "saturday" => 80.0 } })
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 12.5)
    night = Pricing::Calculator.new(booking(start_date: MONDAY, end_date: Date.new(2025, 12, 2)),
                                    beds: [ @bunk ]).call.nights.first

    # 10% of 79.00 is 9.875 → 9.88 (half-even would give 9.88 too, but
    # 99.125 → 99.13 pins the mode).
    assert_equal BigDecimal("9.88"), night.override_discount_amount
    assert_equal BigDecimal("69.12"), night.final_price
    assert_equal BigDecimal("99.13"), Pricing::Amounts.round(BigDecimal("99.125"))
  end

  test "the pricing snapshot round-trips through its reader" do
    result = calculate(member_booking)
    parsed = Snapshots::PricingSnapshot.from_h(result.snapshot, version: Pricing::SnapshotBuilder::SNAPSHOT_VERSION)

    assert_equal BigDecimal("98.00"), parsed.total
    assert_equal 2, parsed.beds_occupied
    assert_equal 1, parsed.night_breakdown.size
  end

  test "the discount snapshot round-trips through its reader" do
    result = calculate(member_booking)
    parsed = Snapshots::DiscountSnapshot.from_h(result.discount_snapshot,
                                               version: Pricing::SnapshotBuilder::SNAPSHOT_VERSION)
    claim = parsed.claims.first

    assert_equal "RM60", claim.fetch("tier_code")
    assert_equal 6, claim.fetch("credits")
    assert_equal 30, claim.fetch("percentage")
  end

  test "bed_count prices the same mix before allocation" do
    allocated = Pricing::Calculator.new(booking(bed_count: 2), beds: [ @bunk, @double ]).call
    quoted = Pricing::Calculator.new(booking(bed_count: 2), bed_count: 2).call

    assert_equal allocated.total, quoted.total
    assert_equal allocated.base_price, quoted.base_price
    assert_equal 2, quoted.nights.first.beds
  end

  test "a mixed party discounts each claim's own share at its own tier" do
    mixed = booking(bed_count: 2, is_member_booking: true, credit_claims: [
      { credits: 6, bed_count: 1 },
      { credits: 1, bed_count: 1 }
    ])
    night = calculate(mixed).nights.first

    # 140 base. RM60 gets 30% of its 70 share (21), RM30 gets 5% of 70 (3.50).
    assert_equal BigDecimal("24.50"), night.member_discount_amount
    assert_equal BigDecimal("115.50"), night.final_price
    assert_equal [ BigDecimal("21.00"), BigDecimal("3.50") ], night.credit_discounts
  end

  test "a zero-credit claim leaves its beds undiscounted" do
    mixed = booking(bed_count: 2, is_member_booking: true, credit_claims: [
      { credits: 6, bed_count: 1 },
      { credits: 0, bed_count: 1 }
    ])
    night = calculate(mixed).nights.first

    # 140 base. RM60 gets 30% of its 70 share (21), member-zero gets 0.
    assert_equal BigDecimal("21.00"), night.member_discount_amount
    assert_equal BigDecimal("119.00"), night.final_price
    assert_equal [ BigDecimal("21.00"), BigDecimal("0.00") ], night.credit_discounts
  end

  test "member-zero and non-member stay separate in price and snapshot" do
    MemberDiscount.find_by!(code: MemberDiscount::MEMBER_ZERO_CODE).update!(percentage: 10)

    member = booking(bed_count: 2, is_member_booking: true, credit_claims: [
      { credits: 6, bed_count: 1 },
      { credits: 0, bed_count: 1 }
    ])
    guest = booking(bed_count: 2, is_member_booking: false)

    member_result = calculate(member)
    guest_result = calculate(guest)

    # 140 base. RM60 gets 21, member-zero gets 10% of its 70 share (7).
    assert_equal BigDecimal("28.00"), member_result.member_discount_amount
    assert_equal BigDecimal("112.00"), member_result.total
    assert_equal BigDecimal("0.00"), guest_result.member_discount_amount
    assert_equal BigDecimal("140.00"), guest_result.total
    assert_operator member_result.total, :<, guest_result.total

    member_claims = member_result.discount_snapshot.fetch("claims")
    assert_equal %w[RM60 member_zero], member_claims.map { |claim| claim.fetch("tier_code") }
    assert_equal %w[21.00 7.00], member_claims.map { |claim| claim.fetch("discount_amount") }
    assert_equal "non_member",
                 guest_result.discount_snapshot.fetch("claims").first.fetch("tier_code")
  end

  test "a bed booking with partial claims raises instead of underquoting" do
    partial = build_booking_record(
      lodge: @lodge,
      start_date: MONDAY,
      end_date: Date.new(2025, 12, 2),
      bed_count: 2,
      is_member_booking: true,
      credit_claims: [ { credits: 6, bed_count: 1 } ]
    )

    error = assert_raises(PricingServiceError) do
      Pricing::Calculator.new(partial, beds: @beds).call
    end

    assert_match(/claim coverage/i, error.message)
  end

  test "a tier-restricted override needs every claim in its filter" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_member_tiers: [ "RM60" ])
    mixed = booking(bed_count: 2, is_member_booking: true, credit_claims: [
      { credits: 6, bed_count: 1 },
      { credits: 1, bed_count: 1 }
    ])

    night = calculate(mixed).nights.first

    assert_equal BigDecimal("0.00"), night.override_discount_amount
  end

  test "a tier-restricted override applies when every claim shares the tier" do
    build_pricing_override(lodge: @lodge, effect_type: "percentage_off", effect_value: 10,
                           applies_to_member_tiers: [ "RM60" ])
    booking = booking(bed_count: 2, is_member_booking: true, credit_claims: [
      { credits: 6, bed_count: 2 }
    ])

    night = calculate(booking).nights.first

    assert_equal BigDecimal("9.80"), night.override_discount_amount
  end

  private

  def booking(**attributes)
    build_booking(
      lodge: @lodge,
      start_date: MONDAY,
      end_date: Date.new(2025, 12, 2),
      bed_count: @beds.size,
      **attributes
    )
  end

  def member_booking(**attributes)
    booking(is_member_booking: true, member_work_party_credits: 6, **attributes)
  end

  def lodge_booking(**attributes)
    Policy.find_by!(target_kind: "lodge", target_id: @lodge.id).update!(allows_whole_target: true)
    booking(booking_kind: "lodge", price_basis: "lodge", **attributes)
  end

  def calculate(a_booking)
    Pricing::Calculator.new(a_booking, beds: @beds).call
  end
end
