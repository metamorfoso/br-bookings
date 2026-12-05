require "test_helper"

class PaymentsReconcileCheckoutsJobTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @lodge = build_lodge
    @fake = build_fake_provider
  end

  test "re-enqueues a stuck unprocessed inbox event" do
    event = StripeEvent.create!(
      event_id: "evt_stuck",
      type: "checkout.session.completed",
      checkout_session_id: "cs_stuck",
      payload: {},
      created_at: 3.minutes.ago
    )

    assert_enqueued_with(job: Payments::ProcessPaymentJob) do
      Payments::ReconcileCheckoutsJob.new.perform
    end

    assert_equal 0, event.reload.processed_at.to_i
  end

  test "applies a paid attempt whose application is still pending" do
    booking = pending_booking
    attempt = paid_attempt(booking)
    attempt.update_columns(updated_at: 2.minutes.ago)

    assert_difference -> { booking.payments.applied.count }, 1 do
      Payments::ReconcileCheckoutsJob.new.perform
    end

    assert_predicate booking.reload, :confirmed?
  end

  test "polls a complete unpaid attempt while the booking waits" do
    booking = pending_booking
    session = @fake.create_session(booking: booking)
    attempt = build_checkout_attempt(booking: booking,
      provider: "fake",
      session_id: session.id,
      provider_status: "complete",
      payment_status: "unpaid",
      outcome: "pending",
      provider_amount: 10_000,
      provider_currency: "nzd"
    )
    attempt.update_columns(updated_at: 3.minutes.ago)

    # The provider settled the funds; the browser never came back and the
    # webhook was lost.
    @fake.order = :redirect_first
    @fake.pay!(session.id, outcome: :paid)

    Payments.with_provider(@fake) do
      Payments::ReconcileCheckoutsJob.new.perform
    end

    assert_predicate attempt.reload, :outcome_paid?
    assert_predicate booking.reload, :confirmed?
  end

  test "expires an open attempt whose session outlived the hold" do
    booking = pending_booking
    session = @fake.create_session(booking: booking)
    attempt = build_checkout_attempt(booking: booking,
      provider: "fake",
      session_id: session.id,
      provider_expires_at: 10.minutes.ago
    )
    @fake.sessions[session.id]["expires_at"] = 10.minutes.ago

    Payments.with_provider(@fake) do
      Payments::ReconcileCheckoutsJob.new.perform
    end

    assert_predicate attempt.reload, :outcome_expired?
    assert_enqueued_with(job: Payments::ExpireCheckoutSessionJob)
  end

  private

  def pending_booking
    build_submitted_booking(
      lodge: @lodge,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
  end

  def paid_attempt(booking)
    build_checkout_attempt(booking: booking,
      outcome: "paid",
      provider_status: "complete",
      payment_status: "paid"
    )
  end
end
