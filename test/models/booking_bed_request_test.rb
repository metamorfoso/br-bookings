require "test_helper"

class BookingBedRequestTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19).
  setup do
    @lodge = build_lodge
  end

  # --- The request (domain §3.9a, §11.21) ---------------------------------

  test "the bed kind must be a known kind" do
    request = BookingBedRequest.new(booking: build_booking(lodge: @lodge), bed_kind: "pod", bed_count: 1)

    assert_not request.valid?
    assert_includes request.errors[:bed_kind], "is not included in the list"
  end

  test "the bed count must be positive" do
    request = BookingBedRequest.new(booking: build_booking(lodge: @lodge), bed_kind: "bunk", bed_count: 0)

    assert_not request.valid?
    assert_includes request.errors[:bed_count], "must be greater than 0"
  end

  test "the bed count must be an integer" do
    request = BookingBedRequest.new(booking: build_booking(lodge: @lodge), bed_kind: "bunk", bed_count: 1.5)

    assert_not request.valid?
    assert_includes request.errors[:bed_count], "must be an integer"
  end

  test "a booking cannot ask for the same kind twice" do
    booking = build_booking(lodge: @lodge)
    BookingBedRequest.create!(booking: booking, bed_kind: "double", bed_count: 1)

    duplicate = BookingBedRequest.new(booking: booking, bed_kind: "double", bed_count: 2)

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:bed_kind], "has already been taken"
  end

  test "different bookings may ask for the same kind" do
    BookingBedRequest.create!(booking: build_booking(lodge: @lodge), bed_kind: "double", bed_count: 1)

    other = BookingBedRequest.new(booking: build_booking(lodge: @lodge), bed_kind: "double", bed_count: 1)

    assert other.valid?
  end

  test "a booking may ask for a mix of kinds" do
    booking = build_booking(lodge: @lodge)
    BookingBedRequest.create!(booking: booking, bed_kind: "double", bed_count: 1)
    BookingBedRequest.create!(booking: booking, bed_kind: "bunk", bed_count: 2)

    assert_equal 2, booking.bed_requests.count
    assert_equal 3, booking.bed_requests.sum(:bed_count)
  end

  # --- Database constraints (domain §3.9a) --------------------------------

  test "the database refuses a zero count" do
    booking = build_booking(lodge: @lodge)

    assert_raises ActiveRecord::StatementInvalid do
      BookingBedRequest.connection.execute(<<~SQL.squish)
        INSERT INTO booking_bed_requests (booking_id, bed_kind, bed_count, created_at, updated_at)
        VALUES ('#{booking.id}', 'bunk', 0, NOW(), NOW())
      SQL
    end
  end

  test "the database refuses a duplicate kind for one booking" do
    booking = build_booking(lodge: @lodge)
    BookingBedRequest.create!(booking: booking, bed_kind: "double", bed_count: 1)

    assert_raises ActiveRecord::StatementInvalid do
      BookingBedRequest.connection.execute(<<~SQL.squish)
        INSERT INTO booking_bed_requests (booking_id, bed_kind, bed_count, created_at, updated_at)
        VALUES ('#{booking.id}', 'double', 2, NOW(), NOW())
      SQL
    end
  end
end
