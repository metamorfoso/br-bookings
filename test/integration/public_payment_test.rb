require "test_helper"

class PublicPaymentTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  START = Time.zone.today + 30
  TURBO_STREAM = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "a bed booking submit lands on the stub provider through the payment handoff" do
    submit_bed_booking

    assert_response :see_other
    assert_equal start_booking_payment_path, URI.parse(response.location).path

    follow_redirect!
    assert_response :see_other
    assert_equal stub_booking_payment_path, URI.parse(response.location).path
    session_id = checkout_session_id(response.location)
    assert_match(/cs_stub_/, session_id)

    booking = Booking.order(:created_at).last
    attempt = booking.checkout_attempts.sole
    assert_equal session_id, attempt.session_id
    assert_equal "open", attempt.provider_status
    assert_equal "unpaid", attempt.payment_status
    assert_equal "pending", attempt.outcome

    follow_redirect!
    assert_response :success
    assert_select ".stub-payment-badge"
    assert_select "form[action^='#{booking_payment_path}']"
    assert_select "input[name='token']", count: 0
    assert_match(/stands in for Stripe-hosted Checkout/, response.body)
    assert_match(/Test payment. No real money will be taken./, response.body)
    assert_select "a", text: /Cancel and return/
  end

  test "a whole-lodge submit lands on the access page, not the payment screen" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: lodge)

    get availability_lodge_path(lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)
    params = booking_params(nonce, lodge: lodge, booking_kind: "lodge", bed_counts: nil)
    post review_bookings_path, params: params, headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(quoted_total: total.to_s)

    assert_response :see_other
    path = URI.parse(response.location).path
    assert_match %r{\A/bookings/[A-Za-z0-9_-]+\z}, path
    refute_equal start_booking_payment_path, path
    token = path.split("/").last
    assert_predicate Booking.find_by_confirmation_token(token), :pending_admin_approval?
  end

  test "the stub provider page shows the session, amount and no booking token" do
    token, booking = create_pending_booking
    session_id = open_stub_checkout(token)

    assert_response :success
    assert_select ".stub-payment-badge", text: "Stub payment provider"
    assert_select ".stub-payment" do
      assert_select "dt", text: "Amount due"
      assert_match(/NZ\$ #{Pricing::Amounts.format(booking.total)}/, response.body)
      assert_select "dt", text: "Checkout session"
      assert_match(/#{Regexp.escape(session_id)}/, response.body)
      assert_select "input[type='submit'][value='Pay now (test)']"
    end
    assert_select "input[name='token']", count: 0
    refute_includes response.body, token
  end

  test "the payment handoff renders an unavailable page when payment is not configured" do
    submit_bed_booking

    with_payment_processor("manual") do
      get start_booking_payment_path

      assert_response :success
      assert_match(/Payment is not configured yet/, response.body)
      assert_select ".payment-context"
      refute_match(/Test payment. No real money will be taken./, response.body)
    end
  end

  test "the stub provider page is 404 when the stub is disabled" do
    token, = create_pending_booking
    session_id = start_checkout(token)

    with_payment_processor("manual") do
      get stub_booking_payment_path(session_id: session_id)

      assert_response :not_found
    end
  end

  test "the payment handoff, stub and confirmation are no-store and no-referrer" do
    token, = create_pending_booking

    get booking_path(token)
    get start_booking_payment_path

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_equal "noindex", response.headers["X-Robots-Tag"]

    follow_redirect!

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]

    post booking_payment_path(session_id: request.query_parameters["session_id"])
    run_payment_jobs
    follow_redirect!

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]

    follow_redirect!

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
  end

  test "paying confirms the booking and lands on the token-bearing confirmation page" do
    token, booking = create_pending_booking
    session_id = open_stub_checkout(token)

    post booking_payment_path(session_id: session_id)

    assert_response :see_other
    assert_equal booking_payment_return_path,
                 URI.parse(response.location).path
    assert_equal session_id, checkout_session_id(response.location)

    # The stub delivers a signed webhook that enqueues the application job.
    # Until it runs the booking is still pending.
    assert_predicate booking.reload, :pending_payment?

    run_payment_jobs

    follow_redirect!

    assert_response :see_other
    assert_equal booking_path(token), URI.parse(response.location).path

    follow_redirect!

    assert_response :success
    assert_equal "/bookings/#{token}", request.path
    assert_predicate booking.reload, :confirmed?
    assert_equal 1, booking.payments.charges.succeeded.count
    assert_select "h1", text: "Booking confirmed"
    assert_match(/Your booking is confirmed./, response.body)
    assert_match(/emailed your booking details/, response.body)
    assert_match(/payment@example.com/, response.body)
    assert_select ".booking-details"
    assert_select "a[href='#{cancel_booking_path(token)}']", text: "Cancel this booking"
  end

  test "a pending booking with no payment attempt invites payment" do
    token, booking = create_pending_booking

    get booking_path(token)

    assert_response :success
    assert_match(/Your booking is not confirmed yet/, response.body)
    assert_select "h1", text: "Booking not confirmed"
    assert_match(/Payment has not been started yet/, response.body)
    assert_select "a[href='#{start_booking_payment_path}']", text: "Pay now"
  end

  test "a pending booking with an open attempt projects the payment state and polls" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)

    get booking_path(token)

    assert_response :success
    assert_select ".payment-wait[data-controller='payment-status']"
    assert_select "[data-payment-status-url-value*='#{session_id}']"
    assert_select "#payment-status[data-payment-state='not_completed']"
    assert_select "h1", text: "Payment not completed"
    assert_match(/Payment not completed/, response.body)
    assert_select "a[href='#{start_booking_payment_path}']", text: "Try payment again"
    assert_select ".payment-status-reference", count: 0
    assert_select ".booking-details" do
      assert_select "dt", text: "Lodge"
      assert_select "dt", text: "Dates"
      assert_select "dt", text: "Total"
    end
  end

  test "a pending booking with a failed attempt projects the failure state" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)

    Payments.provider.complete_session(session_id, outcome: :async_failed)
    run_payment_jobs

    get booking_path(token)

    assert_response :success
    assert_select "#payment-status[data-payment-state='payment_failed']"
    assert_select "h1", text: "Payment failed"
    assert_match(/Payment did not complete/, response.body)
    assert_select "a[href='#{start_booking_payment_path}']", text: "Try payment again"
  end

  test "a pending booking page with too little hold left does not offer a retry" do
    token, booking = create_pending_booking
    booking.update!(pending_expires_at: 20.minutes.from_now)

    get booking_path(token)

    assert_response :success
    assert_match(/Start again to book these dates/, response.body)
    assert_select "a", text: "Try payment again", count: 0
    assert_select "a", text: "Pay now", count: 0
  end

  test "an unknown payment session renders the reusable error page" do
    get stub_booking_payment_path(session_id: "cs_nope")

    assert_response :not_found
    assert_select "h1", text: "Payment not found"
    assert_select "a[href='#{root_path}']", text: "Back to lodges"
  end

  test "the checkout completes without the booking token in the browser session" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)

    # A Stripe webhook or a return in another browser has no booking cookie.
    # The signed checkout session alone must identify the booking.
    reset!

    post booking_payment_path(session_id: session_id)
    run_payment_jobs

    assert_response :see_other
    assert_equal booking_payment_return_path,
                 URI.parse(response.location).path
    assert_equal session_id, checkout_session_id(response.location)

    follow_redirect!

    # No token in this browser: show the read-only confirmation and never
    # mint or rotate the token.
    assert_response :success
    assert_predicate booking.reload, :confirmed?
    assert_match(/Your booking is confirmed./, response.body)
    assert_match(/#{Regexp.escape(booking.reference)}/, response.body)
    refute_match(%r{/bookings/[A-Za-z0-9_-]{20,}}, response.body)
    assert_equal 1, booking.checkout_attempts.count
  end

  test "the return route never rotates the confirmation token" do
    token, booking = create_pending_booking
    before = booking.confirmation_token_hash
    session_id = open_stub_checkout(token)

    post booking_payment_path(session_id: session_id)
    run_payment_jobs

    reset!
    get booking_payment_return_path(session_id: session_id)

    assert_response :success
    assert_equal before, booking.reload.confirmation_token_hash
  end

  test "the tokenless confirmation route is gone" do
    get "/bookings/confirmation"

    assert_response :not_found
  end

  test "the stub pay endpoint is 404 when the stub is disabled" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)

    with_payment_processor("manual") do
      post booking_payment_path(session_id: session_id)

      assert_response :not_found
    end

    assert_predicate booking.reload, :pending_payment?
    assert_equal 0, booking.payments.count
  end

  test "the payment handoff reuses the live attempt on a second visit" do
    token, booking = create_pending_booking

    start_checkout(token)
    session_id = booking.checkout_attempts.sole.session_id

    get start_booking_payment_path

    assert_response :see_other
    assert_equal session_id, checkout_session_id(response.location)
    assert_equal 1, booking.checkout_attempts.count
  end

  test "a hold with less than thirty minutes left does not create a session" do
    token, booking = create_pending_booking
    booking.update!(pending_expires_at: 20.minutes.from_now)

    get booking_path(token)
    get start_booking_payment_path

    assert_response :success
    assert_match(/This hold has expired/, response.body)
    assert_equal 0, booking.checkout_attempts.count
  end

  test "an expired live attempt is superseded by a new session" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)
    old = booking.checkout_attempts.sole
    old.update!(provider_expires_at: 1.minute.ago)

    get start_booking_payment_path

    assert_response :see_other
    new_session_id = checkout_session_id(response.location)
    refute_equal session_id, new_session_id
    assert_equal 2, booking.checkout_attempts.count
    assert_not_nil old.reload.superseded_at
    assert_nil booking.checkout_attempts.find_by(session_id: new_session_id).superseded_at
  end

  test "the payment handoff redirects a confirmed booking to its access page" do
    token, booking = create_pending_booking
    session_id = start_checkout(token)

    post booking_payment_path(session_id: session_id)
    run_payment_jobs

    get booking_path(token)
    get start_booking_payment_path

    assert_response :see_other
    assert_equal booking_path(token), URI.parse(response.location).path
  end

  private

  # The webhook enqueues ProcessPaymentJob. The test adapter would perform it,
  # but Rails' execution-context wrapper trips on this suite, so call the job
  # directly. It still runs the real ReconcileAttempt.
  def run_payment_jobs
    clear_enqueued_jobs
    StripeEvent.where(processed_at: nil).find_each do |event|
      Payments::ProcessPaymentJob.new.perform(event.id)
    end
  end

  def date_params
    { start_date: START.iso8601, end_date: (START + 2).iso8601 }
  end

  def submit_bed_booking
    get availability_lodge_path(@lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)
    params = booking_params(nonce)
    post review_bookings_path, params: params, headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(quoted_total: total.to_s)
  end

  def booking_params(nonce, lodge: @lodge, booking_kind: "bed", bed_counts: { "bunk" => "1", "double" => "1" })
    {
      lodge_id: lodge.id,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: booking_kind,
      bed_counts: bed_counts,
      contact_name: "Payment Booker",
      contact_email: "payment@example.com",
      contact_phone: "021 555 0166",
      booking_nonce: nonce
    }.compact
  end

  def create_pending_booking
    result = BookingCreator.new(
      lodge: @lodge,
      booking_kind: "bed",
      requests: { "bunk" => 1 },
      start_date: START,
      end_date: START + 2,
      contact_name: "Payment Booker",
      contact_email: "payment@example.com",
      contact_phone: "021 555 0166"
    ).call
    BookingSubmitter.new(result.booking).call
    [ result.raw_token, result.booking ]
  end

  # The token is still the form's browser credential, so tests open the
  # handoff the way the booking form does, then read the provider session id.
  def start_checkout(token)
    get booking_path(token)
    get start_booking_payment_path

    assert_response :see_other
    checkout_session_id(response.location)
  end

  def open_stub_checkout(token)
    session_id = start_checkout(token)
    get stub_booking_payment_path(session_id: session_id)
    session_id
  end

  def checkout_session_id(location)
    Rack::Utils.parse_query(URI.parse(location).query)["session_id"]
  end

  def with_payment_processor(value)
    previous = ENV["PAYMENT_PROCESSOR"]
    ENV["PAYMENT_PROCESSOR"] = value
    yield
  ensure
    ENV["PAYMENT_PROCESSOR"] = previous
  end

  def hidden_value(name, body)
    body[/name="#{name}"[^>]*value="([^"]+)"/, 1]
  end

  def extract_total(body)
    body[/name="quoted_total"[^>]*value="([\d.]+)"/, 1].to_d
  end
end
