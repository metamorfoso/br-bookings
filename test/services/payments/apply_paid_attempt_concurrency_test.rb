require "test_helper"

# The two concurrency invariants behind the state model
# (architecture/12-payment-confirmation-states.md §13.6):
#
# - concurrent webhook and return apply one attempt exactly once;
# - the hold sweep and a payment cannot both win.
class PaymentsApplyPaidAttemptConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @lodge = build_lodge
    @booking = build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
    @attempt = build_checkout_attempt(
      booking: @booking,
      outcome: "paid",
      provider_status: "complete",
      payment_status: "paid"
    )
  end

  teardown do
    return if @booking.nil?

    ActiveRecord::Base.connection.execute("TRUNCATE TABLE booking_events")
    CheckoutAttempt.where(booking_id: @booking.id).update_all(payment_id: nil)
    Payment.where(booking_id: @booking.id).delete_all
    CheckoutAttempt.where(booking_id: @booking.id).delete_all
    BedAssignment.where(booking_id: @booking.id).delete_all
    LineItem.where(booking_id: @booking.id).delete_all
    BookingBedRequest.where(booking_id: @booking.id).delete_all
    Booking.where(id: @booking.id).delete_all
    @lodge.delete
  end

  test "concurrent application of one attempt writes one charge and confirms once" do
    results = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Payments::ApplyPaidAttempt.new(CheckoutAttempt.find(@attempt.id)).call
        rescue StandardError => e
          e
        end
      end
    end.map(&:value)

    assert(results.all? { |value| value.is_a?(CheckoutAttempt) }, results.inspect)
    assert_equal 1, Payment.where(booking_id: @booking.id, kind: :charge, status: :succeeded).count
    assert_equal 1, Payment.where(booking_id: @booking.id).where.not(applied_at: nil).count
    assert_equal 1, BookingEvent.where(booking_id: @booking.id, event_type: :confirmed).count
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :confirmed?
    assert_predicate CheckoutAttempt.find(@attempt.id), :application_applied?
  end

  test "the sweep and a payment converge on one end state, never both" do
    sweep = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        AbandonStaleHolds.new(now: @booking.pending_expires_at + 1.second).call
      rescue StandardError => e
        e
      end
    end

    apply = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Payments::ApplyPaidAttempt.new(CheckoutAttempt.find(@attempt.id)).call
      rescue StandardError => e
        e
      end
    end

    [ sweep, apply ].each { |thread| assert thread.join(10), "race thread did not finish" }

    booking = Booking.uncached { Booking.find(@booking.id) }
    attempt = CheckoutAttempt.find(@attempt.id)
    payments = Payment.where(booking_id: @booking.id, kind: :charge, status: :succeeded)

    assert_includes %w[confirmed abandoned], booking.status

    if booking.confirmed?
      assert_equal 1, payments.where.not(applied_at: nil).count
      assert_nil payments.where(applied_at: nil).first
      assert_predicate attempt, :application_applied?
    else
      assert_equal 0, payments.where.not(applied_at: nil).count
      assert_equal 1, payments.count
      assert_predicate attempt, :application_unapplied?
      assert_includes %w[abandoned hold_expired], attempt.application_reason
    end
  end
end
