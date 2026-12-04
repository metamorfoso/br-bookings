require "test_helper"

class PublicPaymentTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30
  TURBO_STREAM = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "a bed booking submit lands on the payment review" do
    submit_bed_booking

    assert_response :see_other
    assert_equal new_booking_payment_path, URI.parse(response.location).path

    follow_redirect!
    assert_response :success
    assert_select ".booking-details"
    assert_select "a[href='#{stub_booking_payment_path}']", text: "Continue to test payment"
    assert_select "form[action='#{booking_payment_path}']", count: 0
    assert_select ".access-link", count: 0
    refute_match(/Test payment. No real money will be taken./, response.body)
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
    refute_equal new_booking_payment_path, path
    token = path.split("/").last
    assert_predicate Booking.find_by_confirmation_token(token), :pending_admin_approval?
  end

  test "the payment review shows the amount, hold expiry and contact details" do
    submit_bed_booking
    follow_redirect!

    booking = Booking.order(:created_at).last
    assert_response :success
    assert_select ".booking-details" do
      assert_select "dt", text: "Amount due"
      assert_select "dt", text: "Hold expires"
    end
    assert_select ".guest-details" do
      assert_select "dt", text: "Name"
      assert_select "dd", text: booking.contact_name
      assert_select "dt", text: "Email"
      assert_select "dd", text: booking.contact_email
      assert_select "dt", text: "Phone"
      assert_select "dd", text: booking.contact_phone
    end
    assert_match(/NZ\$ #{Pricing::Amounts.format(booking.total)}/, response.body)
    assert_match(/#{Regexp.escape(booking.pending_expires_at.to_fs(:long))}/, response.body)
    assert_select "a[href='#{stub_booking_payment_path}']", text: "Continue to test payment"
    assert_select "input[type='hidden'][name='token']", count: 0
    assert_select "input[type='submit'][value='Pay now (test)']", count: 0
  end

  test "the stub provider page shows the fenced test checkout" do
    submit_bed_booking
    follow_redirect!

    get stub_booking_payment_path

    assert_response :success
    assert_select ".stub-payment-badge", text: "Stub payment provider"
    assert_select ".stub-payment" do
      assert_match(/stands in for the hosted payment provider/, response.body)
      assert_select "input[type='hidden'][name='token']"
      assert_select "input[type='submit'][value='Pay now (test)']"
    end
  end

  test "the payment review hides the stub handoff when the stub is disabled" do
    submit_bed_booking
    follow_redirect!

    with_payment_processor("manual") do
      get new_booking_payment_path

      assert_response :success
      assert_select "a[href='#{stub_booking_payment_path}']", count: 0
      assert_match(/Payment is not configured yet/, response.body)
      refute_match(/Test payment. No real money will be taken./, response.body)
    end
  end

  test "the stub provider page is 404 when the stub is disabled" do
    submit_bed_booking
    follow_redirect!

    with_payment_processor("manual") do
      get stub_booking_payment_path

      assert_response :not_found
    end
  end

  test "the payment review, stub and confirmation are no-store and no-referrer" do
    token, = create_pending_booking

    get booking_path(token)
    get new_booking_payment_path

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]

    get stub_booking_payment_path

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]

    post booking_payment_path, params: { token: token }
    follow_redirect!

    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
  end

  test "paying confirms the booking and lands on the token-bearing confirmation page" do
    token, booking = create_pending_booking

    post booking_payment_path, params: { token: token }

    assert_response :see_other
    assert_equal booking_path(token), URI.parse(response.location).path
    assert_match(/Payment received. Your booking is confirmed./, flash[:notice])

    follow_redirect!

    assert_response :success
    assert_equal "/bookings/#{token}", request.path
    assert_predicate booking.reload, :confirmed?
    assert_equal 1, booking.payments.charges.succeeded.count
    assert_match(/Your booking is confirmed./, response.body)
    assert_select ".booking-details"
    assert_select ".access-link", count: 0
    refute_match(/Save your access link/, response.body)
    assert_select ".cancellation-section"
  end

  test "the tokenless confirmation route is gone" do
    get "/bookings/confirmation"

    assert_response :not_found
  end

  test "the stub pay endpoint is 404 when the stub is disabled" do
    token, booking = create_pending_booking

    with_payment_processor("manual") do
      post booking_payment_path, params: { token: token }

      assert_response :not_found
    end

    assert_predicate booking.reload, :pending_payment?
    assert_equal 0, booking.payments.count
  end

  test "the payment screen redirects a confirmed booking to its access page" do
    token, booking = create_pending_booking
    Payments::Capture.new(booking).call

    # Visiting the access page stores the token in the session, which is
    # exactly how the payment screen finds the booking.
    get booking_path(token)
    get new_booking_payment_path

    assert_response :see_other
    assert_equal booking_path(token), URI.parse(response.location).path
  end

  private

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
