require "test_helper"

# The page projection (architecture/12-payment-confirmation-states.md §6,
# §13.4). Each row asserts the first-match order, not just the final label.
class PaymentsReturnStatusTest < ActiveSupport::TestCase
  setup do
    @lodge = build_lodge
    @booking = build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
  end

  test "an unknown session is invalid" do
    assert_equal :invalid, status_for(nil)
  end

  test "a confirmed booking wins over every paid row" do
    attempt = attempt_for(outcome: "paid", application: "pending")
    @booking.update!(status: :confirmed)

    assert_equal :confirmed, status_for(attempt)
  end

  test "a completed booking renders finished, not an error" do
    attempt = attempt_for(outcome: "paid", application: "pending")
    @booking.update!(status: :completed)

    assert_equal :finished, status_for(attempt)
  end

  test "a paid attempt on a confirmable booking is capture_pending" do
    attempt = attempt_for(outcome: "paid", application: "pending")

    assert_equal :capture_pending, status_for(attempt)
  end

  test "a refunded paid attempt renders refunded" do
    attempt = attempt_for(outcome: "paid", application: "reversed")

    assert_equal :refunded, status_for(attempt)
  end

  test "a paid attempt on a cancelled booking is paid_unapplied" do
    attempt = attempt_for(outcome: "paid", application: "pending")
    @booking.update!(status: :cancelled)

    assert_equal :paid_unapplied, status_for(attempt)
  end

  test "a paid attempt that was already rejected is paid_unapplied" do
    attempt = attempt_for(outcome: "paid", application: "unapplied", application_reason: "abandoned")
    @booking.update!(status: :abandoned)

    assert_equal :paid_unapplied, status_for(attempt)
  end

  test "an unpaid cancellation renders cancelled, not paid_unapplied" do
    attempt = attempt_for(outcome: "pending")
    @booking.update!(status: :cancelled)

    assert_equal :cancelled, status_for(attempt)
  end

  test "a failed async payment renders payment_failed even after the hold sweep" do
    attempt = attempt_for(outcome: "failed", provider_status: "complete")
    @booking.update!(status: :abandoned, pending_expires_at: 1.minute.ago)

    assert_equal :payment_failed, status_for(attempt)
  end

  test "an expired attempt renders expired" do
    attempt = attempt_for(outcome: "expired", provider_status: "expired")

    assert_equal :expired, status_for(attempt)
  end

  test "a lapsed hold with nothing paid renders expired" do
    attempt = attempt_for(outcome: "pending")
    @booking.update!(pending_expires_at: 1.minute.ago)

    assert_equal :expired, status_for(attempt)
  end

  test "a retrieve error with a pending outcome renders provider_unavailable" do
    attempt = attempt_for(outcome: "pending")

    assert_equal :provider_unavailable, status_for(attempt, retrieve_error: true)
  end

  test "a complete but unpaid session is processing" do
    attempt = attempt_for(outcome: "pending", provider_status: "complete", payment_status: "unpaid")

    assert_equal :processing, status_for(attempt)
  end

  test "an open unpaid session is not_completed" do
    attempt = attempt_for(outcome: "pending", provider_status: "open", payment_status: "unpaid")

    assert_equal :not_completed, status_for(attempt)
  end

  test "a superseded attempt with no payment never claims paid_unapplied" do
    attempt = attempt_for(outcome: "pending", provider_status: "open", superseded_at: Time.current)

    assert_equal :not_completed, status_for(attempt)
  end

  test "anything else is unknown" do
    attempt = attempt_for(outcome: "pending", provider_status: "complete", payment_status: "paid")
    # A provider complete/paid snapshot with a pending outcome is contradictory
    # local data: it falls through to unknown rather than guessing.
    attempt.update_columns(outcome: CheckoutAttempt.outcomes[:pending],
                           provider_status: CheckoutAttempt.provider_statuses[:complete],
                           payment_status: CheckoutAttempt.payment_statuses[:paid])

    assert_equal :unknown, status_for(attempt.reload)
  end

  private

  def status_for(attempt, retrieve_error: false)
    Payments::ReturnStatus.new(attempt, booking: @booking.reload, retrieve_error: retrieve_error).state
  end

  def attempt_for(outcome:, application: "pending", provider_status: "complete",
                  payment_status: nil, application_reason: nil, **attributes)
    payment_status ||= outcome == "paid" ? "paid" : "unpaid"

    build_checkout_attempt(booking: @booking,
      outcome: outcome,
      application: application,
      application_reason: application_reason,
      provider_status: provider_status,
      payment_status: payment_status,
      **attributes
    )
  end
end
