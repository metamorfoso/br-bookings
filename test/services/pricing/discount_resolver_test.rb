require "test_helper"

# Selects the MemberDiscount tier for a booking (domain §3.14).
class Pricing::DiscountResolverTest < ActiveSupport::TestCase
  START_DATE = Date.new(2025, 12, 1)

  setup do
    @lodge = build_bookable_lodge
  end

  test "a guest gets the non-member tier at zero percent" do
    tier = resolve(booking)

    assert_equal "non_member", tier.code
    assert_equal 0, tier.percentage.to_i
    assert_equal 0, tier.claimed_credits
  end

  test "a guest's claimed credits are ignored" do
    tier = resolve(booking(is_member_booking: false, member_work_party_credits: 10))

    assert_equal "non_member", tier.code
    assert_equal 0, tier.claimed_credits
  end

  test "a member with one credit gets RM30" do
    tier = resolve(member_booking(credits: 1))

    assert_equal "RM30", tier.code
    assert_equal 5, tier.percentage.to_i
    assert_equal 1, tier.claimed_credits
  end

  test "the credit boundaries select the documented tiers" do
    {
      2 => "RM40",
      4 => "RM50",
      6 => "RM60",
      10 => "RM80",
      99 => "RM80"
    }.each do |credits, expected|
      tier = resolve(member_booking(credits: credits))

      assert_equal expected, tier.code, "expected #{credits} credits to select #{expected}"
      assert_equal credits, tier.claimed_credits
    end
  end

  test "a member with zero credits gets no discount" do
    tier = resolve(member_booking(credits: 0))

    assert_equal "non_member", tier.code
    assert_equal 0, tier.percentage.to_i
    assert_equal 0, tier.claimed_credits
  end

  test "a member with nil credits gets no discount" do
    tier = resolve(member_booking(credits: nil))

    assert_equal "non_member", tier.code
    assert_equal 0, tier.claimed_credits
  end

  test "a lodge-specific tier beats the global tier" do
    scoped = build_member_discount(code: "lodge_tier", lodge: @lodge, min_credits: 1,
                                   max_credits: 2, percentage: 25)
    tier = resolve(member_booking(credits: 1))

    assert_equal scoped, tier.record
    assert_equal 25, tier.percentage.to_i
  end

  test "a lodge and type tier beats a lodge-only tier" do
    type = build_accommodation_type(code: "self_catered")
    build_member_discount(code: "lodge_only", lodge: @lodge, min_credits: 1,
                          max_credits: 2, percentage: 15)
    both = build_member_discount(code: "lodge_and_type", lodge: @lodge, accommodation_type: type,
                                 min_credits: 1, max_credits: 2, percentage: 20)
    tier = resolve(member_booking(credits: 1, accommodation_type: type))

    assert_equal both, tier.record
  end

  test "a type-specific tier matches the booking's type" do
    type = build_accommodation_type(code: "self_catered")
    scoped = build_member_discount(code: "type_tier", accommodation_type: type,
                                   min_credits: 1, max_credits: 2, percentage: 30)
    tier = resolve(member_booking(credits: 1, accommodation_type: type))

    assert_equal scoped, tier.record
  end

  test "a tier for another lodge or type does not match" do
    build_member_discount(code: "other_lodge", lodge: build_lodge, min_credits: 1,
                          max_credits: 2, percentage: 99)
    build_member_discount(code: "other_type", accommodation_type: build_accommodation_type(code: "catered"),
                          min_credits: 1, max_credits: 2, percentage: 99)
    tier = resolve(member_booking(credits: 1))

    assert_equal "RM30", tier.code
  end

  test "an inactive tier is ignored" do
    build_member_discount(code: "inactive", lodge: @lodge, min_credits: 1,
                          max_credits: 2, percentage: 99, active: false)
    tier = resolve(member_booking(credits: 1))

    assert_equal "RM30", tier.code
  end

  test "a member with credits and a broken tier table raises" do
    MemberDiscount.delete_all

    assert_raises(DiscountTierNotFound) { resolve(member_booking(credits: 3)) }
  end

  private

  def booking(**attributes)
    build_booking(lodge: @lodge, start_date: START_DATE, end_date: Date.new(2025, 12, 3), **attributes)
  end

  def member_booking(credits:, **attributes)
    booking(is_member_booking: true, member_work_party_credits: credits, **attributes)
  end

  def resolve(a_booking)
    Pricing::DiscountResolver.new(a_booking).call
  end
end
