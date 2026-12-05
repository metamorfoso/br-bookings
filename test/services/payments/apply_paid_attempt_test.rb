require "test_helper"

# Booking application for a paid attempt (architecture/12-payment-confirmation-
# states.md §5.4, §13.6). A business rejection is data, not an exception.
class PaymentsApplyPaidAttemptTest < ActiveSupport::TestCase
  setup do
    @lodge = build_lodge
    @booking = pending_booking
  end

  test "a confirmable paid attempt writes one applied charge and confirms" do
    attempt = paid_attempt(@booking)

    Payments::ApplyPaidAttempt.new(attempt).call

    attempt.reload
    assert_predicate attempt, :application_applied?
    assert_equal "applied", attempt.application
    assert_not_nil attempt.applied_at

    charge = @booking.reload.applied_charge
    assert charge.present?
    assert_equal attempt.id, charge.checkout_attempt_id
    assert_equal BigDecimal("100.00"), charge.amount
    assert_predicate @booking, :confirmed?

    events = @booking.booking_events.reload.ordered.map(&:event_type)
    assert_equal %w[payment_succeeded confirmed], events
  end

  test "is idempotent" do
    attempt = paid_attempt(@booking)
    Payments::ApplyPaidAttempt.new(attempt).call

    assert_no_difference -> { Payment.count } do
      Payments::ApplyPaidAttempt.new(attempt.reload).call
    end

    assert_equal 1, @booking.payments.charges.succeeded.count
  end

  test "a duplicate paid attempt on a confirmed booking is recorded unapplied" do
    first = paid_attempt(@booking)
    Payments::ApplyPaidAttempt.new(first).call
    assert_predicate @booking.reload, :confirmed?
    first.update!(superseded_at: Time.current)

    second = paid_attempt(@booking, session_id: "cs_second")
    alert = nil
    subscriber = ActiveSupport::Notifications.subscribe("payments.charge_unapplied") do |_name, _start, _finish, _id, payload|
      alert = payload
    end

    Payments::ApplyPaidAttempt.new(second).call

    second.reload
    assert_predicate second, :application_unapplied?
    assert_predicate second, :application_reason_duplicate?
    assert_equal 2, @booking.payments.charges.succeeded.count
    assert_equal 1, @booking.payments.applied.count
    assert_nil second.payment.reload.applied_at
    assert_equal "duplicate", alert[:reason]
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "a paid attempt after the hold lapsed is recorded unapplied" do
    @booking.update!(pending_expires_at: 1.minute.ago)
    attempt = paid_attempt(@booking)

    Payments::ApplyPaidAttempt.new(attempt).call

    assert_attempt_unapplied(attempt, "hold_expired")
    assert_predicate @booking.reload, :pending_payment?
    assert_equal 1, @booking.payments.charges.succeeded.count
  end

  test "a paid attempt on a cancelled booking is recorded unapplied" do
    @booking.update!(status: :cancelled)
    attempt = paid_attempt(@booking)

    Payments::ApplyPaidAttempt.new(attempt).call

    assert_attempt_unapplied(attempt, "cancelled")
  end

  test "a paid attempt on an abandoned booking is recorded unapplied" do
    @booking.update!(status: :abandoned)
    attempt = paid_attempt(@booking)

    Payments::ApplyPaidAttempt.new(attempt).call

    assert_attempt_unapplied(attempt, "abandoned")
  end

  test "an amount mismatch records the charge, sets the reason, and does not confirm" do
    attempt = paid_attempt(@booking, provider_amount: 12_345)

    Payments::ApplyPaidAttempt.new(attempt).call

    assert_attempt_unapplied(attempt, "amount_mismatch")
    assert_predicate @booking.reload, :pending_payment?
    assert_equal BigDecimal("123.45"), attempt.payment.reload.amount
    assert_nil attempt.payment.applied_at
  end

  test "a currency mismatch records an unapplied charge" do
    attempt = paid_attempt(@booking, provider_currency: "aud")

    Payments::ApplyPaidAttempt.new(attempt).call

    assert_attempt_unapplied(attempt, "amount_mismatch")
  end

  test "a non-paid attempt produces no charge" do
    attempt = build_checkout_attempt(booking: @booking, outcome: "pending")

    assert_no_difference -> { Payment.count } do
      Payments::ApplyPaidAttempt.new(attempt).call
    end
    assert_predicate attempt.reload, :application_pending?
  end

  test "a superseded paid attempt still records a charge and lands unapplied" do
    first = paid_attempt(@booking)
    Payments::ApplyPaidAttempt.new(first).call
    first.update!(superseded_at: Time.current)

    second = paid_attempt(@booking, session_id: "cs_late")
    second.update!(superseded_at: Time.current)
    Payments::ApplyPaidAttempt.new(second).call

    assert_predicate second.reload, :application_unapplied?
    assert_equal 2, @booking.payments.charges.succeeded.count
  end

  private

  def pending_booking(status: :pending_payment)
    build_submitted_booking(
      lodge: @lodge,
      status: status,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
  end

  def paid_attempt(booking, **attributes)
    build_checkout_attempt(booking: booking,
      outcome: "paid",
      provider_status: "complete",
      payment_status: "paid",
      **attributes
    )
  end

  def assert_attempt_unapplied(attempt, reason)
    attempt.reload
    assert_predicate attempt, :application_unapplied?
    assert_equal reason, attempt.application_reason
    assert_equal 1, attempt.booking.payments.charges.succeeded.count
    assert_nil attempt.payment.reload.applied_at
  end
end
