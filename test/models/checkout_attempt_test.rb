require "test_helper"

# The monotonic attempt state machine (architecture/12-payment-confirmation-
# states.md §5.3, §13.5).
class CheckoutAttemptTest < ActiveSupport::TestCase
  setup do
    @booking = build_submitted_booking(total: BigDecimal("100.00"), pending_expires_at: 1.hour.from_now)
    @attempt = build_checkout_attempt(booking: @booking)
  end

  test "pending moves to paid, failed, and expired" do
    paid = build_checkout_attempt(booking: new_booking)
    paid.record_snapshot!(snapshot(status: "complete", payment_status: "paid"))
    assert_predicate paid, :outcome_paid?

    failed = build_checkout_attempt(booking: new_booking)
    failed.record_snapshot!(snapshot(status: "complete", payment_status: "unpaid",
                                     event_type: "checkout.session.async_payment_failed"))
    assert_predicate failed, :outcome_failed?

    expired = build_checkout_attempt(booking: new_booking)
    expired.record_snapshot!(snapshot(status: "expired", payment_status: "unpaid"))
    assert_predicate expired, :outcome_expired?
  end

  test "a duplicate event records the event id and changes nothing else" do
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "paid", event_id: "evt_1"))
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "paid", event_id: "evt_2"))

    @attempt.reload
    assert_predicate @attempt, :outcome_paid?
    assert_equal "evt_2", @attempt.last_event_id
  end

  test "paid beats a stale failure and alerts" do
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "unpaid",
                                       event_type: "checkout.session.async_payment_failed"))
    assert_predicate @attempt.reload, :outcome_failed?

    alerted = false
    subscriber = ActiveSupport::Notifications.subscribe("payments.contradiction") { alerted = true }

    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "paid", event_id: "evt_late"))

    assert_predicate @attempt.reload, :outcome_paid?
    assert alerted
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "a stale failure does not move a paid attempt" do
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "paid", event_id: "evt_paid"))
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "unpaid",
                                       event_type: "checkout.session.async_payment_failed",
                                       event_id: "evt_failed"))

    assert_predicate @attempt.reload, :outcome_paid?
    assert_equal "evt_paid", @attempt.last_event_id
  end

  test "record_not_found! marks the attempt expired" do
    @attempt.record_not_found!

    assert_predicate @attempt.reload, :provider_status_expired?
    assert_predicate @attempt, :outcome_expired?
  end

  test "record_not_found! never demotes a paid attempt" do
    @attempt.record_snapshot!(snapshot(status: "complete", payment_status: "paid"))
    @attempt.record_not_found!

    assert_predicate @attempt.reload, :outcome_paid?
  end

  test "the outcome rank orders pending below failed and expired below paid" do
    assert_operator CheckoutAttempt::OUTCOME_RANK["pending"], :<, CheckoutAttempt::OUTCOME_RANK["failed"]
    assert_equal CheckoutAttempt::OUTCOME_RANK["failed"], CheckoutAttempt::OUTCOME_RANK["expired"]
    assert_operator CheckoutAttempt::OUTCOME_RANK["expired"], :<, CheckoutAttempt::OUTCOME_RANK["paid"]
  end

  private

  def new_booking
    build_submitted_booking(total: BigDecimal("100.00"), pending_expires_at: 1.hour.from_now)
  end

  def snapshot(status:, payment_status:, event_type: nil, event_id: nil)
    Payments::CheckoutSession.new(
      id: @attempt.session_id,
      status: status,
      payment_status: payment_status,
      event_type: event_type,
      event_id: event_id,
      amount_total: 10_000,
      currency: "nzd"
    )
  end
end
