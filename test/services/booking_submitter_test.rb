require "test_helper"

class BookingSubmitterTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
    build_pricing_table(lodge: @lodge)
  end

  def bed_booking(lodge: @lodge, **attributes)
    booking = build_booking(lodge: lodge, booking_kind: "bed", **attributes)
    yield booking if block_given?
    booking
  end

  test "submitting writes the assignment rows" do
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "double")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
      build_booking_bed_request(booking: b, bed_kind: "double", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    # Two beds across two nights: one row per bed per night.
    assert_equal 4, booking.bed_assignments.count
    assert_equal %w[bunk double], booking.beds.distinct.map(&:kind).sort
  end

  test "submitting moves the booking to pending payment" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert_predicate booking, :pending_payment?
  end

  test "submitting records the requested event" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert booking.booking_events.exists?(event_type: :requested)
  end

  test "submitting starts the hold window" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert_not_nil booking.pending_expires_at
    assert_operator booking.pending_expires_at, :>, Time.current
    assert_operator booking.pending_expires_at, :<=, Time.current + Booking::PENDING_HOLD_WINDOW + 1.minute
  end

  test "a whole-lodge booking goes to admin approval and has no expiry" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")

    booking = build_booking(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 2)

    BookingSubmitter.new(booking).call

    assert_predicate booking, :pending_admin_approval?
    assert_nil booking.pending_expires_at
    # Two beds across two nights.
    assert_equal 4, booking.bed_assignments.count
  end

  test "a whole-lodge booking is refused when a bed is already held, not with a database error" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")

    held = build_booking(lodge: lodge, booking_kind: "bed")
    build_booking_bed_request(booking: held, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(held).call

    whole = build_booking(lodge: lodge, booking_kind: "lodge", bed_count: 2, party_size: 2)

    assert_raises(WholeLodgeUnavailable) { BookingSubmitter.new(whole).call }

    assert_predicate whole, :draft?
    assert_equal 0, whole.bed_assignments.count
    refute whole.booking_events.exists?(event_type: :requested)
  end

  test "a refused booking stays in draft with no assignments and no event" do
    build_bed(lodge: @lodge, kind: "double")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    assert_raises(BedRequestUnfulfillable) { BookingSubmitter.new(booking).call }

    assert_predicate booking, :draft?
    assert_equal 0, booking.bed_assignments.count
    refute booking.booking_events.exists?(event_type: :requested)
  end

  test "a refused booking leaves the beds free for someone else" do
    bed = build_bed(lodge: @lodge, kind: "double")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    assert_raises(BedRequestUnfulfillable) { BookingSubmitter.new(booking).call }

    availability = Availability::BedAvailability.new(lodge: @lodge, start_date: booking.start_date,
                                                                    end_date: booking.end_date)
    assert availability.free?(bed)
  end

  test "submitting a booking the lodge does not offer is refused" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: false)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")

    booking = bed_booking(lodge: lodge) do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    assert_raises(LodgeNotBookable) { BookingSubmitter.new(booking).call }
    assert_predicate booking, :draft?
  end

  test "submitting an already-submitted booking is refused" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    # A second submit is not a second allocation: the booking has already
    # left draft, so the submitter refuses it before touching the beds.
    assert_raises(BookingNotSubmittable) { BookingSubmitter.new(booking).call }
    assert_equal "pending_payment", booking.reload.status
  end

  test "the assignment rows are written inside the transaction" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    # The rows exist and the booking left draft, so the transaction
    # committed as a whole.
    assert_predicate booking, :pending_payment?
    assert_equal 2, booking.bed_assignments.count
  end

  # --- Pricing inside submit (domain §4.4, §6.2) --------------------------

  test "submitting prices the booking after allocation" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert booking.priced?
    assert_operator booking.total, :>, 0
    assert_equal 2, booking.pricing_snapshot!.nights.size
    assert_equal 2, booking.line_items.count
  end

  test "the snapshot's bed capacities match the allocated beds" do
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: @lodge, kind: "double", capacity: 2)

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
      build_booking_bed_request(booking: b, bed_kind: "double", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    snapshot = booking.pricing_snapshot!
    allocated = booking.beds.distinct.order(:capacity, :id).to_a

    assert_equal allocated.map(&:id), snapshot.raw.dig("target", "bed_ids")
    assert_equal allocated.map(&:capacity), snapshot.bed_capacities
    assert_equal 2, snapshot.beds_occupied
  end

  test "a pricing failure rolls back the hold and leaves the booking in draft" do
    lodge = build_bookable_lodge
    build_bed(lodge: lodge, kind: "bunk")

    booking = bed_booking(lodge: lodge) do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    assert_raises(PricingTableNotFound) { BookingSubmitter.new(booking).call }

    booking.reload
    assert_predicate booking, :draft?
    assert_equal 0, booking.bed_assignments.count
    refute booking.priced?
    refute booking.booking_events.exists?(event_type: :requested)
  end

  test "a successful submit prices the booking and still starts the hold" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert booking.priced?
    assert_not_nil booking.pending_expires_at
    assert_operator booking.pending_expires_at, :>, Time.current
  end

  # --- Price guard (architecture/09-public-booking-flow-plan.md D6) -------

  test "a matching expected_total submits normally" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end
    expected = Pricing::Quote.new(booking).call.total

    BookingSubmitter.new(booking, expected_total: expected).call

    assert_predicate booking, :pending_payment?
    assert_equal expected, booking.total
  end

  test "a mismatched expected_total raises PriceChanged and leaves a clean draft" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    error = assert_raises(PriceChanged) do
      BookingSubmitter.new(booking, expected_total: BigDecimal("1.00")).call
    end

    assert_equal BigDecimal("1.00"), error.expected
    assert_operator error.actual, :>, 0

    booking.reload
    assert_predicate booking, :draft?
    assert_equal 0, booking.bed_assignments.count
    assert_equal 0, booking.line_items.count
    refute booking.priced?
    refute booking.booking_events.exists?
  end

  test "no expected_total preserves the existing behaviour" do
    build_bed(lodge: @lodge, kind: "bunk")

    booking = bed_booking do |b|
      build_booking_bed_request(booking: b, bed_kind: "bunk", bed_count: 1)
    end

    BookingSubmitter.new(booking).call

    assert_predicate booking, :pending_payment?
  end
end
