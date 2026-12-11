require "test_helper"

# The rule models resolve "most specific match wins" with an explicit
# ORDER BY expression (domain §3.14, §3.15, §3.7). These tests pin the
# ordering so a refactor cannot quietly change which rule wins.
class RuleOrderingTest < ActiveSupport::TestCase
  # --- MemberDiscount (domain §3.14) --------------------------------------

  test "a lodge-scoped tier beats a global tier" do
    global = build_member_discount(code: "global", min_credits: 1, max_credits: nil)
    scoped = build_member_discount(code: "scoped", min_credits: 1, max_credits: nil,
                                    lodge: build_lodge)

    ordered = ordered_member_discounts(global, scoped)

    assert_equal scoped, ordered.first
    assert_equal global, ordered.last
  end

  test "a lodge and type scoped tier beats a lodge-only tier" do
    lodge = build_lodge
    type = build_accommodation_type(code: "self_catered")
    lodge_only = build_member_discount(code: "lodge_only", min_credits: 1, lodge: lodge)
    both = build_member_discount(code: "both", min_credits: 1, lodge: lodge,
                                 accommodation_type: type)

    ordered = ordered_member_discounts(lodge_only, both)

    assert_equal both, ordered.first
    assert_equal lodge_only, ordered.last
  end

  test "a higher minimum credits wins when specificity ties" do
    low = build_member_discount(code: "low", min_credits: 1, max_credits: 5)
    high = build_member_discount(code: "high", min_credits: 3, max_credits: 5)

    ordered = ordered_member_discounts(low, high)

    assert_equal high, ordered.first
    assert_equal low, ordered.last
  end

  test "the seeded tiers do not overlap" do
    tiers = MemberDiscount.where(is_default: true).order(:min_credits, :max_credits).to_a

    tiers.each_cons(2) do |lower, higher|
      assert_operator lower.max_credits, :<=, higher.min_credits,
                      "#{lower.code} [#{lower.min_credits}, #{lower.max_credits}) overlaps " \
                      "#{higher.code} [#{higher.min_credits}, #{higher.max_credits})"
    end
  end

  test "non member is the empty range and member zero owns zero credits" do
    non_member = MemberDiscount.find_by!(code: "non_member")
    member_zero = MemberDiscount.find_by!(code: "member_zero")
    rm30 = MemberDiscount.find_by!(code: "RM30")

    assert_equal [ 0, 0 ], [ non_member.min_credits, non_member.max_credits ]
    assert_equal [ 0, 1 ], [ member_zero.min_credits, member_zero.max_credits ]
    assert_equal 1, rm30.min_credits
    assert_equal member_zero, MemberDiscount.covering(0).by_specificity.first
  end

  test "a tier covers credits in the half open range" do
    tier = build_member_discount(code: "rm30", min_credits: 1, max_credits: 2)

    assert_not tier.covers_credits?(0)
    assert tier.covers_credits?(1)
    assert_not tier.covers_credits?(2)
  end

  test "a tier with no upper bound covers any credit count" do
    tier = build_member_discount(code: "rm80", min_credits: 10, max_credits: nil)

    assert tier.covers_credits?(10)
    assert tier.covers_credits?(1000)
    assert_not tier.covers_credits?(9)
  end

  # --- CancellationPolicyRule (domain §3.15) -----------------------------

  test "a lodge-scoped rule beats a global rule" do
    global = build_cancellation_rule(name: "global", days_before_check_in_min: 14)
    scoped = build_cancellation_rule(name: "scoped", days_before_check_in_min: 14,
                                      lodge: build_lodge)

    ordered = ordered_cancellation_rules(global, scoped)

    assert_equal scoped, ordered.first
    assert_equal global, ordered.last
  end

  test "a lodge and type scoped rule beats a lodge-only rule" do
    lodge = build_lodge
    type = build_accommodation_type(code: "self_catered")
    lodge_only = build_cancellation_rule(name: "lodge_only", days_before_check_in_min: 14,
                                         lodge: lodge)
    both = build_cancellation_rule(name: "both", days_before_check_in_min: 14,
                                   lodge: lodge, accommodation_type: type)

    ordered = ordered_cancellation_rules(lodge_only, both)

    assert_equal both, ordered.first
    assert_equal lodge_only, ordered.last
  end

  test "a higher days before check in minimum wins when specificity ties" do
    low = build_cancellation_rule(name: "low", days_before_check_in_min: 7)
    high = build_cancellation_rule(name: "high", days_before_check_in_min: 14)

    ordered = ordered_cancellation_rules(low, high)

    assert_equal high, ordered.first
    assert_equal low, ordered.last
  end

  test "priority breaks a tie within the same specificity and minimum" do
    first = build_cancellation_rule(name: "first", days_before_check_in_min: 14, priority: 1)
    second = build_cancellation_rule(name: "second", days_before_check_in_min: 14, priority: 2)

    ordered = ordered_cancellation_rules(first, second)

    assert_equal first, ordered.first
    assert_equal second, ordered.last
  end

  test "a rule covers days until check in in the half open range" do
    rule = build_cancellation_rule(name: "half", days_before_check_in_min: 7,
                                   days_before_check_in_max: 14)

    assert_not rule.covers_days_before_check_in?(6)
    assert rule.covers_days_before_check_in?(7)
    assert rule.covers_days_before_check_in?(13)
    assert_not rule.covers_days_before_check_in?(14)
  end

  test "the seeded cancellation rules are the documented three" do
    rules = CancellationPolicyRule.where(is_default: true).order(:days_before_check_in_min).to_a

    assert_equal 3, rules.size
    assert_equal [ 0, 7, 14 ], rules.map(&:days_before_check_in_min)
    assert_equal [ 0, 50, 100 ], rules.map { |r| r.refund_percentage.to_i }
  end

  # --- PricingTable (domain §3.7) ----------------------------------------

  test "a lodge-scoped table beats an accommodation type table" do
    type = build_accommodation_type(code: "self_catered")
    lodge_table = build_pricing_table(name: "lodge table", scope_kind: "lodge",
                                       scope_id: build_lodge.id)
    type_table = build_pricing_table(name: "type table", scope_kind: "accommodation_type",
                                      scope_id: type.id)

    ordered = ordered_pricing_tables(type_table, lodge_table)

    assert_equal lodge_table, ordered.first
    assert_equal type_table, ordered.last
  end

  test "an accommodation type table is the least specific" do
    type = build_accommodation_type(code: "self_catered")
    type_table = build_pricing_table(name: "type table", scope_kind: "accommodation_type",
                                      scope_id: type.id)
    lodge_table = build_pricing_table(name: "lodge table", scope_kind: "lodge",
                                       scope_id: build_lodge.id)

    ordered = ordered_pricing_tables(type_table, lodge_table)

    assert_equal lodge_table, ordered.first
    assert_equal type_table, ordered.last
  end

  test "a more recent table wins when specificity ties" do
    lodge = build_lodge
    older = build_pricing_table(name: "older", scope_kind: "lodge", scope_id: lodge.id,
                                 valid_from: Date.new(2025, 1, 1))
    newer = build_pricing_table(name: "newer", scope_kind: "lodge", scope_id: lodge.id,
                                 valid_from: Date.new(2025, 6, 1))

    ordered = ordered_pricing_tables(older, newer)

    assert_equal newer, ordered.first
    assert_equal older, ordered.last
  end

  test "cells for a basis return the night type rates" do
    table = build_pricing_table(
      name: "Summer",
      scope_kind: "lodge",
      scope_id: build_lodge.id,
      cells: {
        "bed" => { "weekday" => 70.0, "saturday" => 80.0 },
        "lodge" => { "weekday" => 140.0, "saturday" => 160.0 }
      }
    )

    assert_equal({ "weekday" => 70.0, "saturday" => 80.0 }, table.cells_for("bed"))
    assert_equal 160.0, table.rate_for("lodge", "saturday")
  end

  test "a basis with no entry is not priceable" do
    table = build_pricing_table(
      name: "Bed only",
      scope_kind: "lodge",
      scope_id: build_lodge.id,
      cells: { "bed" => { "weekday" => 70.0 } }
    )

    assert_not table.priceable?("lodge")
    assert table.priceable?("bed")
  end

  private

  # The seeded reference rows are in the table too, so the ordering is
  # applied to just the records the test created. The scope does not change
  # the ORDER BY expression, only which rows it is applied to.
  def ordered_member_discounts(*records)
    MemberDiscount.where(id: records.map(&:id)).by_specificity.to_a
  end

  def ordered_cancellation_rules(*records)
    CancellationPolicyRule.where(id: records.map(&:id)).by_specificity.to_a
  end

  def ordered_pricing_tables(*records)
    PricingTable.where(id: records.map(&:id)).by_specificity.to_a
  end

  def build_member_discount(code:, min_credits:, max_credits: nil, percentage: 10,
                            lodge: nil, accommodation_type: nil)
    MemberDiscount.create!(
      code: code,
      display_name: code,
      min_credits: min_credits,
      max_credits: max_credits,
      percentage: percentage,
      lodge: lodge,
      accommodation_type: accommodation_type,
      valid_from: Date.new(2025, 1, 1)
    )
  end

  def build_cancellation_rule(name:, days_before_check_in_min:, days_before_check_in_max: nil,
                              refund_percentage: 50, priority: 0, lodge: nil,
                              accommodation_type: nil)
    CancellationPolicyRule.create!(
      name: name,
      days_before_check_in_min: days_before_check_in_min,
      days_before_check_in_max: days_before_check_in_max,
      refund_percentage: refund_percentage,
      priority: priority,
      lodge: lodge,
      accommodation_type: accommodation_type,
      valid_from: Date.new(2025, 1, 1)
    )
  end

  def build_pricing_table(name:, scope_kind:, scope_id:, valid_from: Date.new(2025, 1, 1),
                          cells: {})
    PricingTable.create!(
      name: name,
      scope_kind: scope_kind,
      scope_id: scope_id,
      valid_from: valid_from,
      cells: cells
    )
  end
end
