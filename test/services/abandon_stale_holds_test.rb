require "test_helper"

class AbandonStaleHoldsTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
    build_pricing_table(lodge: @lodge)
    build_bed(lodge: @lodge, kind: "bunk")
  end

  test "abandons a lapsed hold and releases its beds" do
    booking = held_booking(expires_at: 1.minute.ago)

    ids = AbandonStaleHolds.new(now: Time.current).call

    assert_equal [ booking.id ], ids
    assert_predicate booking.reload, :abandoned?
    assert_equal 0, booking.bed_assignments.count
  end

  test "records the status change and release attributed to the system" do
    booking = held_booking(expires_at: 1.minute.ago)

    AbandonStaleHolds.new(now: Time.current).call

    events = booking.booking_events.reload.order(:created_at, :id).last(2)
    assert_equal %w[status_changed beds_released], events.map(&:event_type)
    events.each do |event|
      assert_equal "system", event.actor_kind
      assert_equal "abandon_pending_payment", event.actor_identifier
    end
  end

  test "the status change diff names the old and new states" do
    booking = held_booking(expires_at: 1.minute.ago)

    AbandonStaleHolds.new(now: Time.current).call

    event = booking.booking_events.reload.of_type(:status_changed).order(:created_at, :id).last
    assert_equal({ "old" => "pending_payment", "new" => "abandoned" }, event.diff_snapshot["status"])
  end

  test "abandons an approved whole-lodge hold once its window lapses" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")

    result = BookingCreator.new(
      **build_creator_intake(lodge: lodge, booking_kind: "lodge", requests: nil, party_size: 1)
    ).call
    booking = BookingSubmitter.new(result.booking).call
    booking.approve!
    booking.update!(pending_expires_at: 1.minute.ago)

    ids = AbandonStaleHolds.new(now: Time.current).call

    assert_equal [ booking.id ], ids
    assert_predicate booking.reload, :abandoned?
    assert_equal 0, booking.bed_assignments.count
  end

  test "leaves an unexpired pending payment hold untouched" do
    booking = held_booking(expires_at: 1.hour.from_now)
    assignments = booking.bed_assignments.count

    ids = AbandonStaleHolds.new(now: Time.current).call

    assert_empty ids
    assert_predicate booking.reload, :pending_payment?
    assert_equal assignments, booking.bed_assignments.count
  end

  test "leaves non pending-payment bookings untouched" do
    statuses = %i[pending_admin_approval confirmed abandoned]
    bookings = statuses.map do |status|
      build_booking(lodge: @lodge, status: status, pending_expires_at: 1.minute.ago)
    end

    assert_no_difference -> { BookingEvent.count } do
      assert_empty AbandonStaleHolds.new(now: Time.current).call
    end

    bookings.zip(statuses).each do |booking, status|
      assert_equal status.to_s, booking.reload.status
    end
  end

  test "leaves a pending payment booking with no expiry untouched" do
    booking = build_booking(lodge: @lodge, status: :pending_payment, pending_expires_at: nil)

    assert_empty AbandonStaleHolds.new(now: Time.current).call
    assert_predicate booking.reload, :pending_payment?
  end

  test "returns only the ids it abandoned and is idempotent" do
    booking = held_booking(expires_at: 1.minute.ago)
    service = AbandonStaleHolds.new(now: Time.current)

    assert_equal [ booking.id ], service.call

    assert_no_difference -> { BookingEvent.count } do
      assert_empty service.call
    end
  end

  test "skips a booking that is no longer pending payment" do
    booking = held_booking(expires_at: 1.minute.ago)
    booking.update!(status: :cancelled)

    assert_empty AbandonStaleHolds.new(now: Time.current).call
    assert_predicate booking.reload, :cancelled?
  end

  test "releases the beds for a new booking" do
    booking = held_booking(expires_at: 1.minute.ago)

    AbandonStaleHolds.new(now: Time.current).call

    result = BookingCreator.new(
      **build_creator_intake(
        lodge: @lodge,
        requests: { "bunk" => 1 },
        start_date: booking.start_date,
        end_date: booking.end_date,
        party_size: 1
      )
    ).call
    replacement = BookingSubmitter.new(result.booking).call

    assert_predicate replacement, :pending_payment?
    assert_equal 1, replacement.beds.distinct.count
  end

  private

  def held_booking(expires_at:, **attributes)
    start = attributes.delete(:start_date) || (Time.zone.today + 30)
    end_date = attributes.delete(:end_date) || (start + 2)

    booking = build_booking(
      lodge: @lodge,
      booking_kind: "bed",
      start_date: start,
      end_date: end_date,
      **attributes
    )
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(booking).call
    booking.update!(pending_expires_at: expires_at)
    booking
  end
end
