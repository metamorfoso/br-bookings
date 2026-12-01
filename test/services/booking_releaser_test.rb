require "test_helper"

class BookingReleaserTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
    build_pricing_table(lodge: @lodge)
    build_bed(lodge: @lodge, kind: "bunk")
  end

  def held_booking
    booking = build_booking(lodge: @lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(booking).call
    booking
  end

  test "cancelling releases the beds" do
    booking = held_booking
    assert_equal 2, booking.bed_assignments.count

    BookingReleaser.new(booking).cancel!

    assert_predicate booking, :cancelled?
    assert_equal 0, booking.bed_assignments.count
  end

  test "cancelling records the beds released event" do
    booking = held_booking

    BookingReleaser.new(booking).cancel!

    assert booking.booking_events.exists?(event_type: :beds_released)
  end

  test "cancelling records the cancelled event" do
    booking = held_booking

    BookingReleaser.new(booking).cancel!

    assert booking.booking_events.exists?(event_type: :cancelled)
  end

  test "the released beds become free again" do
    booking = held_booking
    bed = booking.beds.first

    BookingReleaser.new(booking).cancel!

    availability = Availability::BedAvailability.new(lodge: @lodge, start_date: booking.start_date,
                                                                    end_date: booking.end_date)
    assert availability.free?(bed)
  end

  test "abandoning releases the beds" do
    booking = held_booking

    BookingReleaser.new(booking).abandon!

    assert_predicate booking, :abandoned?
    assert_equal 0, booking.bed_assignments.count
    assert booking.booking_events.exists?(event_type: :beds_released)
  end

  test "declining releases the beds" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    booking = build_booking(lodge: lodge, booking_kind: "lodge", bed_count: 1, party_size: 1)
    BookingSubmitter.new(booking).call
    assert_equal 2, booking.bed_assignments.count

    BookingReleaser.new(booking).decline!

    assert_predicate booking, :cancelled?
    assert_equal 0, booking.bed_assignments.count
    assert booking.booking_events.exists?(event_type: :beds_released)
  end

  test "releasing a booking with no beds records nothing extra" do
    booking = build_booking(lodge: @lodge, booking_kind: "bed")
    booking.update!(status: :pending_payment)

    BookingReleaser.new(booking).cancel!

    refute booking.booking_events.exists?(event_type: :beds_released)
  end
end
