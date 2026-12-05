require "test_helper"

# The payment confirmation matrix (architecture/12-payment-confirmation-
# states.md §13.3, §13.7, §13.9). These drive the real controllers, inbox,
# jobs, locks, and projection through the fake provider at the one seam.
class PaymentConfirmationStatesTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @lodge = build_lodge
    @fake = build_fake_provider
    @booking = build_submitted_booking(
      lodge: @lodge,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
    @attempt = create_attempt
  end

  test "webhook first, job pending: capture_pending then confirmed after the job" do
    pay!(outcome: :paid)
    assert_predicate @attempt.reload, :outcome_paid?
    assert_predicate @attempt, :application_pending?
    assert_predicate @booking.reload, :pending_payment?

    get_return

    assert_response :success
    assert_select "#payment-status[data-payment-state='capture_pending']"
    assert_select "h1", text: "Payment received"
    assert_match(/Payment received\. Confirming your booking/, response.body)

    perform_payment_jobs
    get_return

    assert_select "#payment-status[data-payment-state='confirmed']"
    assert_select "h1", text: "Booking confirmed"
    assert_predicate @booking.reload, :confirmed?
    assert_equal 1, @booking.payments.applied.count
  end

  test "webhook first, job run, then return: confirmed" do
    pay!(outcome: :paid)
    perform_payment_jobs

    get_return

    assert_select "#payment-status[data-payment-state='confirmed']"
    assert_select "h1", text: "Booking confirmed"
    assert_equal 1, @booking.payments.applied.count
    assert_predicate @attempt.reload, :application_applied?
  end

  test "redirect first, event held: the return retrieves and confirms" do
    @fake.order = :redirect_first
    pay!(outcome: :paid)

    assert_equal 1, @fake.held_event_count

    get_return

    assert_select "#payment-status[data-payment-state='confirmed']"
    assert_predicate @booking.reload, :confirmed?
    assert_equal 1, @booking.payments.applied.count
    assert(@fake.calls.any? { |call| call[:call] == :retrieve_session })
  end

  test "a dropped event is recovered by the return retrieve" do
    @fake.drop_next_event
    pay!(outcome: :paid)

    assert_equal 0, StripeEvent.count

    get_return

    assert_select "#payment-status[data-payment-state='confirmed']"
    assert_equal 1, @booking.payments.applied.count
  end

  test "a duplicate webhook is deduplicated and adds no charge" do
    pay!(outcome: :paid)
    perform_payment_jobs
    payload = @fake.delivered_events.last

    assert_no_difference -> { StripeEvent.count } do
      post_signed_webhook(payload)
    end

    assert_response :ok
    assert_equal 1, @booking.payments.charges.succeeded.count
    assert_equal 1, @booking.payments.applied.count
  end

  test "expired then paid: the paid event wins and alerts" do
    pay!(outcome: :expired)
    perform_payment_jobs
    assert_predicate @attempt.reload, :outcome_expired?

    alerted = false
    subscriber = ActiveSupport::Notifications.subscribe("payments.contradiction") { alerted = true }

    pay!(outcome: :paid)
    perform_payment_jobs

    assert_predicate @attempt.reload, :outcome_paid?
    assert_predicate @booking.reload, :confirmed?
    assert alerted
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "async success after the hold lapsed: paid_unapplied" do
    @booking.update!(pending_expires_at: 1.minute.ago)

    pay!(outcome: :async_succeeded)
    perform_payment_jobs

    get_return

    assert_select "#payment-status[data-payment-state='paid_unapplied']"
    assert_select "h1", text: "Payment received, booking not confirmed"
    charge = @booking.payments.charges.succeeded.sole
    assert_nil charge.applied_at
    assert_predicate @attempt.reload, :application_reason_hold_expired?
    assert_predicate @booking.reload, :pending_payment?
  end

  test "async failure then the sweep: payment_failed, not expired" do
    pay!(outcome: :async_failed)
    perform_payment_jobs
    assert_predicate @attempt.reload, :outcome_failed?

    @booking.update!(pending_expires_at: 1.minute.ago)
    AbandonStaleHolds.new(now: Time.current).call
    assert_predicate @booking.reload, :abandoned?

    get_return

    assert_select "#payment-status[data-payment-state='payment_failed']"
    assert_select "h1", text: "Payment failed"
    assert_equal 0, @booking.payments.charges.count
  end

  test "an amount mismatch records an unapplied charge and alerts" do
    alerted = false
    subscriber = ActiveSupport::Notifications.subscribe("payments.charge_unapplied") do |_name, _start, _finish, _id, payload|
      alerted = payload[:reason] == "amount_mismatch"
    end

    pay!(outcome: :amount_mismatch)
    perform_payment_jobs

    get_return

    assert_select "#payment-status[data-payment-state='paid_unapplied']"
    assert_predicate @attempt.reload, :application_reason_amount_mismatch?
    assert_predicate @booking.reload, :pending_payment?
    assert_nil @booking.payments.charges.succeeded.sole.applied_at
    assert alerted
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
  end

  test "a second paid attempt after the first confirms leaves one applied charge" do
    pay!(outcome: :paid)
    perform_payment_jobs
    assert_predicate @booking.reload, :confirmed?
    first = @attempt
    first.update!(superseded_at: Time.current)

    second = create_attempt(session: @fake.create_session(booking: @booking))
    @fake.pay!(second.session_id, outcome: :paid)
    perform_payment_jobs

    assert_predicate second.reload, :application_unapplied?
    assert_predicate second, :application_reason_duplicate?
    assert_equal 2, @booking.payments.charges.succeeded.count
    assert_equal 1, @booking.payments.applied.count
  end

  test "the return page includes the booking context" do
    get_return

    assert_select ".payment-context" do
      assert_select "dt", text: "Lodge"
      assert_select "dd", text: @lodge.name
      assert_select "dt", text: "Dates"
      assert_select "dt", text: "Total"
    end
    assert_match(/NZ\$ 100\.00/, response.body)
  end

  test "the status endpoint reads the database only" do
    pay!(outcome: :paid)
    @fake.calls.clear

    as_fake { get booking_payment_status_path(session_id: @attempt.session_id) }

    assert_response :success
    assert_select "#payment-status[data-payment-state='capture_pending']"
    assert(@fake.calls.none? { |call| call[:call] == :retrieve_session })
    assert_match(/#{Regexp.escape(@booking.reference)}/, response.body)
    refute_match(/cs_/, response.body)
  end

  test "a provider timeout renders provider_unavailable, not invalid or 500" do
    @fake.fail_next_retrieve

    get_return

    assert_response :success
    assert_select "#payment-status[data-payment-state='provider_unavailable']"
    assert_select "h1", text: "Payment status unavailable"
  end

  test "an unknown session id is a 404 with no booking details" do
    get booking_payment_return_path(session_id: "cs_missing")

    assert_response :not_found
    refute_match(/#{Regexp.escape(@booking.reference)}/, response.body)
  end

  test "return and status are no-store, noindex and no-referrer" do
    get_return

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_equal "noindex", response.headers["X-Robots-Tag"]

    as_fake { get booking_payment_status_path(session_id: @attempt.session_id) }

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_equal "noindex", response.headers["X-Robots-Tag"]
  end

  test "a tampered webhook body is rejected" do
    body = { id: "evt_bad", type: "checkout.session.completed" }.to_json
    post "/webhooks/stripe",
         params: body,
         headers: { "CONTENT_TYPE" => "application/json",
                    "Stripe-Signature" => "v1=deadbeef" }

    assert_response :bad_request
    assert_equal 0, StripeEvent.count
  end

  test "a webhook for a session with no attempt is acknowledged and marked processed" do
    session = @fake.create_session(booking: @booking)
    as_fake { @fake.pay!(session.id) }

    event = StripeEvent.sole
    Payments::ProcessPaymentJob.new.perform(event.id)

    assert_predicate event.reload, :processed?
    assert_equal 0, @booking.payments.count
  end

  private

  def create_attempt(session: nil)
    session ||= @fake.create_session(booking: @booking)

    build_checkout_attempt(booking: @booking,
      provider: "fake",
      session_id: session.id,
      provider_status: session.status,
      payment_status: session.payment_status,
      provider_amount: session.amount_total,
      provider_currency: session.currency,
      provider_expires_at: session.expires_at
    )
  end

  def as_fake(&block)
    Payments.with_provider(@fake, &block)
  end

  def pay!(outcome:)
    as_fake { @fake.pay!(@attempt.session_id, outcome: outcome) }
  end

  def get_return
    as_fake do
      get booking_payment_return_path(session_id: @attempt.session_id)
    end
  end

  def post_signed_webhook(payload)
    body = payload.to_json
    as_fake do
      post "/webhooks/stripe",
           params: body,
           headers: { "CONTENT_TYPE" => "application/json",
                      "Stripe-Signature" => Payments::WebhookSignature.sign(body) }
    end
  end
end
