require "test_helper"

# Persists the pricing result once, with its snapshots and line items
# (domain §6.1, §6.2, §3.12; decisions D5, D7).
class BookingPricerTest < ActiveSupport::TestCase
  START_DATE = Date.new(2025, 12, 1)
  END_DATE = Date.new(2025, 12, 3)

  setup do
    @lodge = build_bookable_lodge
    build_pricing_table(lodge: @lodge)
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    @beds = [ @double, @bunk ]
  end

  test "persists the base price, discount and total" do
    booking = price

    assert_equal BigDecimal("280.00"), booking.base_price
    assert_equal BigDecimal("0.00"), booking.discount_amount
    assert_equal BigDecimal("280.00"), booking.total
  end

  test "persists both snapshots and their version" do
    booking = price

    assert booking.priced?
    assert_equal 1, booking.pricing_snapshot_version
    assert_equal 1, booking.discount_snapshot_version
    assert_equal "bed", booking.pricing_snapshot!.price_basis
    assert_equal "non_member", booking.discount_snapshot!.tier_code
  end

  test "creates one line item per night with the basis kind and order" do
    booking = price

    lines = booking.line_items.ordered.to_a

    assert_equal 2, lines.size
    assert_equal %w[bed_charge bed_charge], lines.map(&:kind)
    assert_equal [ 0, 1 ], lines.map(&:display_order)
    assert_equal [ BigDecimal("140.00"), BigDecimal("140.00") ], lines.map(&:amount)
  end

  test "the line items reconcile exactly to the booking total" do
    booking = price

    assert_equal booking.total, booking.line_items.sum(BigDecimal("0"), &:amount)
  end

  test "line descriptions are built from the snapshot" do
    booking = price

    descriptions = booking.line_items.ordered.map(&:description)

    assert_equal(
      [
        "Mon 1 Dec — 2 beds at #{@lodge.name}",
        "Tue 2 Dec — 2 beds at #{@lodge.name}"
      ],
      descriptions
    )
  end

  test "refuses an already priced booking" do
    booking = price

    assert_raises(AlreadyPriced) { BookingPricer.new(booking, beds: @beds).call }
  end

  test "refuses a booking that is no longer a draft" do
    draft = draft_booking
    draft.update!(status: :pending_payment)

    assert_raises(BookingNotPriceable) { BookingPricer.new(draft, beds: @beds).call }
  end

  test "refuses a flat-rate booking" do
    draft = draft_booking
    draft.update!(flat_rate_override: BigDecimal("100"))

    assert_raises(FlatRateUnsupported) { BookingPricer.new(draft, beds: @beds).call }
  end

  test "the audit event records the three totals" do
    draft = build_booking(lodge: @lodge, start_date: START_DATE, end_date: END_DATE,
                          party_size: 2, is_member_booking: true, member_work_party_credits: 6)
    booking = BookingPricer.new(draft, beds: @beds).call
    event = booking.booking_events.ordered.reload.last

    assert_equal "status_changed", event.event_type
    assert_equal BigDecimal("280.00"), BigDecimal(event.diff_snapshot["base_price"]["new"])
    assert_equal BigDecimal("84.00"), BigDecimal(event.diff_snapshot["discount_amount"]["new"])
    assert_equal BigDecimal("196.00"), BigDecimal(event.diff_snapshot["total"]["new"])
  end

  test "the audit diff does not contain the snapshot blobs" do
    booking = price
    diff = booking.booking_events.ordered.reload.last.diff_snapshot

    Booking::DERIVED_SNAPSHOT_FIELDS.each do |field|
      assert_not diff.key?(field), "the audit diff must not copy #{field}"
    end
  end

  test "a pricing error writes nothing" do
    lodge = build_bookable_lodge
    build_bed(lodge: lodge, kind: "bunk")
    draft = build_booking(lodge: lodge, start_date: START_DATE, end_date: END_DATE, party_size: 1)

    assert_raises(PricingTableNotFound) do
      BookingPricer.new(draft, beds: [ lodge.beds.first ]).call
    end

    draft.reload
    refute draft.priced?
    assert_equal BigDecimal("0.00"), draft.total
    assert_equal 0, draft.line_items.count
    assert_equal 0, draft.booking_events.count
  end

  test "a retry after a rolled-back pricing succeeds" do
    draft = draft_booking

    assert_raises(RuntimeError) do
      Booking.transaction do
        BookingPricer.new(draft, beds: @beds).call
        raise "roll back the submit"
      end
    end

    draft.reload
    refute draft.priced?
    assert_equal 0, draft.line_items.count

    BookingPricer.new(draft, beds: @beds).call

    assert draft.priced?
    assert_equal 2, draft.line_items.count
  end

  private

  def price
    BookingPricer.new(draft_booking, beds: @beds).call
  end

  def draft_booking
    build_booking(lodge: @lodge, start_date: START_DATE, end_date: END_DATE, party_size: 2)
  end
end
