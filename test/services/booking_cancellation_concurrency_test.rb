require "test_helper"

# Two cancellations race for the same booking. `BookingCanceller` takes the
# booking row lock, so one writes the permanent cancellation and the other
# sees it and gets a domain error rather than a unique-index violation.
#
# The threads run on separate connections, so this test is deliberately not
# transactional. It cleans up by hand in `teardown`.
class BookingCancellationConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @lodge = build_lodge
    start = Time.zone.today + 30
    @booking = build_booking(
      lodge: @lodge, status: :confirmed, total: BigDecimal("100.00"),
      start_date: start, end_date: start + 2
    )
    build_charge(booking: @booking, amount: BigDecimal("100.00"))
    @rule = build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
  end

  teardown do
    next if @booking.nil?

    # `booking_events` is append-only at the database level. TRUNCATE
    # bypasses the row trigger; this is a non-transactional writer, so no
    # other test's events are committed here.
    ActiveRecord::Base.connection.execute("TRUNCATE TABLE booking_events")

    BookingCancellation.where(booking_id: @booking.id).delete_all
    Payment.where(booking_id: @booking.id).delete_all
    Booking.where(id: @booking.id).delete_all
    @rule&.delete
    @lodge.delete
  end

  test "one of two racing cancellations wins and the other is refused with a domain error" do
    results = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          BookingCanceller.new(
            Booking.find(@booking.id),
            actor: :self_service,
            reason: :guest_requested
          ).call
          :success
        rescue StandardError => error
          error
        end
      end
    end.map(&:value)

    winners = results.select { |result| result == :success }
    refusals = results.select { |result| result.is_a?(CancellationAlreadyExists) }

    assert_equal 1, winners.size
    assert_equal 1, refusals.size
    assert_equal 1, BookingCancellation.where(booking_id: @booking.id).count
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :cancelled?
  end
end
