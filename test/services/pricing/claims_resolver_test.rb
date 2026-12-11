require "test_helper"

# Resolves each work-party claim to its discount tier (domain §3.14).
class Pricing::ClaimsResolverTest < ActiveSupport::TestCase
  START_DATE = Date.new(2025, 12, 1)

  setup do
    @lodge = build_bookable_lodge
  end

  test "a guest gets one non-member group at zero percent" do
    groups = resolve(booking)
    group = groups.first

    assert_equal 1, groups.size
    assert_equal "non_member", group.code
    assert_equal 0, group.percentage.to_i
    assert_equal 0, group.credits
  end

  test "a guest is never placed in a member tier, even with a crafted claim" do
    guest = build_booking_record(
      lodge: @lodge, start_date: START_DATE, end_date: Date.new(2025, 12, 3),
      is_member_booking: false, member_work_party_credits: 10
    )
    group = resolve(guest).first

    assert_equal "non_member", group.code
    assert_equal 0, group.percentage.to_i
  end

  test "a member with one credit gets RM30" do
    group = resolve(member_booking(credits: 1)).first

    assert_equal "RM30", group.code
    assert_equal 5, group.percentage.to_i
    assert_equal 1, group.credits
  end

  test "the credit boundaries select the documented tiers" do
    {
      2 => "RM40",
      4 => "RM50",
      6 => "RM60",
      10 => "RM80",
      99 => "RM80"
    }.each do |credits, expected|
      group = resolve(member_booking(credits: credits)).first

      assert_equal expected, group.code, "expected #{credits} credits to select #{expected}"
      assert_equal credits, group.credits
    end
  end

  test "a member with zero credits resolves to the zero-credit member tier" do
    group = resolve(member_booking(credits: 0)).first

    assert_equal "member_zero", group.code
    assert_equal 0, group.percentage.to_i
    assert_equal 0, group.credits
  end

  test "a member with nil credits resolves to the zero-credit member tier" do
    group = resolve(member_booking(credits: nil)).first

    assert_equal "member_zero", group.code
    assert_equal 0, group.percentage.to_i
    assert_equal 0, group.credits
  end

  test "a mixed party resolves one tier per claim, in order" do
    booking = build_booking(
      lodge: @lodge, start_date: START_DATE, end_date: Date.new(2025, 12, 3),
      is_member_booking: true, bed_count: 3,
      credit_claims: [
        { credits: 6, bed_count: 2 },
        { credits: 1, bed_count: 1 }
      ]
    )

    groups = resolve(booking)

    assert_equal %w[RM60 RM30], groups.map(&:code)
    assert_equal [ 2, 1 ], groups.map(&:beds)
  end

  test "a zero-credit claim resolves to the zero-credit member tier for its beds" do
    booking = build_booking(
      lodge: @lodge, start_date: START_DATE, end_date: Date.new(2025, 12, 3),
      is_member_booking: true, bed_count: 2,
      credit_claims: [
        { credits: 6, bed_count: 1 },
        { credits: 0, bed_count: 1 }
      ]
    )

    groups = resolve(booking)

    assert_equal %w[RM60 member_zero], groups.map(&:code)
    assert_equal [ 1, 1 ], groups.map(&:beds)
    assert_equal 0, groups.last.percentage.to_i
  end

  test "a lodge-specific tier beats the global tier" do
    scoped = build_member_discount(code: "lodge_tier", lodge: @lodge, min_credits: 1,
                                   max_credits: 2, percentage: 25)
    group = resolve(member_booking(credits: 1)).first

    assert_equal scoped, group.tier.record
    assert_equal 25, group.percentage.to_i
  end

  test "a lodge and type tier beats a lodge-only tier" do
    type = build_accommodation_type(code: "self_catered")
    build_member_discount(code: "lodge_only", lodge: @lodge, min_credits: 1,
                          max_credits: 2, percentage: 15)
    both = build_member_discount(code: "lodge_and_type", lodge: @lodge, accommodation_type: type,
                                 min_credits: 1, max_credits: 2, percentage: 20)
    group = resolve(member_booking(credits: 1, accommodation_type: type)).first

    assert_equal both, group.tier.record
  end

  test "a type-specific tier matches the booking's type" do
    type = build_accommodation_type(code: "self_catered")
    scoped = build_member_discount(code: "type_tier", accommodation_type: type,
                                   min_credits: 1, max_credits: 2, percentage: 30)
    group = resolve(member_booking(credits: 1, accommodation_type: type)).first

    assert_equal scoped, group.tier.record
  end

  test "a tier for another lodge or type does not match" do
    build_member_discount(code: "other_lodge", lodge: build_lodge, min_credits: 1,
                          max_credits: 2, percentage: 99)
    build_member_discount(code: "other_type", accommodation_type: build_accommodation_type(code: "catered"),
                          min_credits: 1, max_credits: 2, percentage: 99)
    group = resolve(member_booking(credits: 1)).first

    assert_equal "RM30", group.code
  end

  test "an inactive tier is ignored" do
    build_member_discount(code: "inactive", lodge: @lodge, min_credits: 1,
                          max_credits: 2, percentage: 99, active: false)
    group = resolve(member_booking(credits: 1)).first

    assert_equal "RM30", group.code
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
    Pricing::ClaimsResolver.new(a_booking).call
  end
end
