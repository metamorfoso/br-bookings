require "test_helper"

class Pricing::QuoteTest < ActiveSupport::TestCase
  MONDAY = Date.new(2026, 12, 7)

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "a quote equals the total BookingPricer writes for the same shape" do
    booking = draft_booking(bed_count: 2)

    quote = Pricing::Quote.new(booking).call
    BookingPricer.new(booking, beds: [ @bunk, @double ]).call

    assert_equal booking.total, quote.total
    assert_equal booking.base_price, quote.base_price
    assert_equal booking.discount_amount, quote.discount_amount
  end

  test "a quote writes nothing" do
    booking = draft_booking
    before = [ BookingEvent.count, LineItem.count, BedAssignment.count ]

    Pricing::Quote.new(booking).call

    assert_equal before, [ BookingEvent.count, LineItem.count, BedAssignment.count ]
    booking.reload
    refute booking.priced?
  end

  test "a whole-lodge quote uses the lodge rate and the active bed count" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    build_pricing_table(lodge: lodge)
    booking = build_booking(lodge: lodge, booking_kind: "lodge", price_basis: "lodge",
                            bed_count: 2, start_date: MONDAY, end_date: MONDAY + 1)

    quote = Pricing::Quote.new(booking).call

    assert_equal BigDecimal("600.00"), quote.total
    assert_equal "lodge", quote.policy.target_kind
    assert_equal 2, quote.nights.first.beds
  end

  test "a guest ignores credits and a member applies the tier" do
    guest = draft_booking(is_member_booking: false, member_work_party_credits: 6)
    member = draft_booking(is_member_booking: true, member_work_party_credits: 6)

    guest_quote = Pricing::Quote.new(guest).call
    member_quote = Pricing::Quote.new(member).call

    assert_operator member_quote.total, :<, guest_quote.total
    assert_operator member_quote.member_discount_amount, :>, 0
    assert_equal 0, guest_quote.member_discount_amount
  end

  test "an unpriced lodge raises PricingServiceError and writes nothing" do
    lodge = build_bookable_lodge
    build_bed(lodge: lodge, kind: "bunk")
    booking = build_booking(lodge: lodge, start_date: MONDAY, end_date: MONDAY + 1)

    assert_no_difference -> { BookingEvent.count } do
      assert_raises(PricingTableNotFound) { Pricing::Quote.new(booking).call }
    end
  end

  private

  def draft_booking(**attributes)
    build_booking(
      lodge: @lodge,
      start_date: MONDAY,
      end_date: MONDAY + 2,
      party_size: 2,
      **attributes
    )
  end
end
