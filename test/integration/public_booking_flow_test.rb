require "test_helper"

class PublicBookingFlowTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30
  TURBO_STREAM = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "the full flow creates a pending booking and lands on the stub provider" do
    get availability_lodge_path(@lodge), params: date_params
    assert_response :success
    assert_select "turbo-frame#booking-panel"
    assert_select "form#booking-form[data-turbo-frame='_top']"
    assert_select ".summary-message", count: 0
    assert_select ".cancellation-terms" do
      assert_select "h2", text: "Cancellation policy"
    end
    nonce = hidden_value("booking_nonce", response.body)

    post review_bookings_path, params: booking_params(nonce), headers: TURBO_STREAM
    assert_response :success
    total = extract_total(response.body)
    assert_operator total, :>, 0

    assert_difference -> { Booking.count }, 1 do
      post bookings_path, params: booking_params(nonce, quoted_total: total.to_s)
    end

    assert_response :see_other
    assert_equal start_booking_payment_path, URI.parse(response.location).path

    follow_redirect!
    assert_response :see_other
    assert_equal stub_booking_payment_path, URI.parse(response.location).path

    follow_redirect!
    assert_response :success
    assert_select ".stub-payment-badge"
    assert_select "input[name='token']", count: 0

    booking = Booking.order(:created_at).last
    assert_predicate booking, :pending_payment?
    assert_equal total, booking.total
    assert_not_nil booking.pending_expires_at
    assert_equal 4, booking.bed_assignments.count
    assert_equal 2, booking.line_items.count
  end

  test "the review total equals the persisted total" do
    params, nonce = start_booking

    post review_bookings_path, params: params.merge(booking_nonce: nonce), headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(booking_nonce: nonce, quoted_total: total.to_s)

    assert_response :see_other
    assert_equal total, Booking.order(:created_at).last.total
  end

  test "a whole-lodge booking reaches admin approval with no expiry" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: lodge)

    get availability_lodge_path(lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)

    params = booking_params(nonce, lodge: lodge, booking_kind: "lodge",
                            bed_counts: nil)
    post review_bookings_path, params: params, headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(quoted_total: total.to_s)

    assert_response :see_other
    assert_match %r{\A/bookings/[A-Za-z0-9_-]+\z}, URI.parse(response.location).path
    token = URI.parse(response.location).path.split("/").last
    booking = Booking.order(:created_at).last
    assert_equal booking, Booking.find_by_confirmation_token(token)
    assert_predicate booking, :pending_admin_approval?
    assert_nil booking.pending_expires_at
    assert_equal 2, booking.beds.distinct.count

    get booking_path(token)
    assert_response :success
    assert_select "h1", text: "Awaiting approval"
  end

  test "member mode applies the member discount on review and submit" do
    with_member_credential do
      post member_verify_path, params: { credential: "s3cret" }

      get availability_lodge_path(@lodge), params: date_params
      nonce = hidden_value("booking_nonce", response.body)

      params = booking_params(nonce, member_work_party_code: "RM60")
      post review_bookings_path, params: params, headers: TURBO_STREAM
      total = extract_total(response.body)

      post bookings_path, params: params.merge(quoted_total: total.to_s)

      assert_response :see_other
      booking = Booking.order(:created_at).last
      assert booking.is_member_booking?
      assert_equal [ 6 ], booking.credit_claims.map(&:credits)
      assert_operator booking.discount_amount, :>, 0
    end
  end

  test "a stale quoted_total streams the new price and writes no booking" do
    params, nonce = start_booking

    assert_no_difference -> { Booking.count } do
      post bookings_path, params: params.merge(booking_nonce: nonce, quoted_total: "1.00"),
                          headers: TURBO_STREAM
    end

    assert_response :success
    assert_match(/price changed/i, response.body)
    assert_match(/name="quoted_total"/, response.body)
    assert_match(/Go to payment/, response.body)
  end

  test "beds taken after the quote stream an explanation and write no booking" do
    params, nonce = start_booking

    holder = build_booking(lodge: @lodge, start_date: START, end_date: START + 2)
    build_booking_bed_request(booking: holder, bed_kind: "bunk", bed_count: 1)
    build_booking_bed_request(booking: holder, bed_kind: "double", bed_count: 1)
    BookingSubmitter.new(holder).call

    assert_no_difference -> { Booking.count } do
      post bookings_path, params: params.merge(booking_nonce: nonce, quoted_total: "999.00"),
                          headers: TURBO_STREAM
    end

    assert_response :success
    assert_match(/No (bunk|double) is free|Only \d+/, response.body)
  end

  test "a model validation failure returns 422 and writes no booking" do
    params, nonce = start_booking

    assert_no_difference -> { Booking.count } do
      post bookings_path, params: params.merge(booking_nonce: nonce, quoted_total: "100.00",
                                               contact_name: "")
    end

    assert_response :unprocessable_entity
    assert_select ".errors"
  end

  test "a second submit with the same nonce does not create another booking" do
    params, nonce = start_booking

    post review_bookings_path, params: params, headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(quoted_total: total.to_s)
    assert_response :see_other

    assert_no_difference -> { Booking.count } do
      post bookings_path, params: params.merge(quoted_total: total.to_s)
    end

    assert_response :see_other
    assert_equal start_booking_payment_path, URI.parse(response.location).path
  end

  test "the payment handoff without a session token redirects to the lodge list" do
    get start_booking_payment_path

    assert_response :see_other
    assert_equal root_path, URI.parse(response.location).path
  end

  test "the access page is no-store and no-referrer" do
    token, booking = create_submitted_booking

    get booking_path(token)

    assert_response :success
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_select "h1", text: "Booking not confirmed"
    assert_select ".booking-details" do
      assert_select "dt", text: "Booking reference"
      assert_select "dd", text: booking.reference
    end
  end

  test "member verification accepts the null origin a no-referrer page sends" do
    previous = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true

    with_member_credential do
      get root_path
      token = css_select("input[name='authenticity_token']").first["value"]

      post member_verify_path,
           params: { credential: "s3cret", authenticity_token: token },
           headers: { "Origin" => "null" }

      assert_redirected_to root_path
      assert_not_nil session[:member_verified_at]
    end
  ensure
    ActionController::Base.allow_forgery_protection = previous
  end

  test "leaving member mode returns to the page it was left from" do
    with_member_credential do
      post member_verify_path, params: { credential: "s3cret", return_to: "/lodges" }
      assert_redirected_to "/lodges"

      delete member_logout_path, params: { return_to: "/lodges?start_date=2027-01-05" }

      assert_redirected_to "/lodges?start_date=2027-01-05"
      assert_nil session[:member_verified_at]
    end
  end

  test "leaving member mode ignores a non-local return path" do
    delete member_logout_path, params: { return_to: "https://evil.example/steal" }

    assert_redirected_to root_path
  end

  test "an unknown token renders the reusable error page" do
    get booking_path("does-not-exist")

    assert_response :not_found
    assert_select "h1", text: "Page not found"
    assert_select ".page-heading p", text: /link may be wrong/
    assert_select "a[href='#{root_path}']", text: "Back to lodges"
  end

  test "an invalid date range cannot be submitted with stale dates" do
    get availability_lodge_path(@lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)

    assert_no_difference -> { Booking.count } do
      post bookings_path, params: booking_params(nonce).merge(
        start_date: START.iso8601,
        end_date: START.iso8601,
        quoted_total: "100.00"
      )
    end

    assert_response :unprocessable_entity
    assert_select ".errors", text: /Check-out must be after check-in/
  end

  private

  def date_params
    { start_date: START.iso8601, end_date: (START + 2).iso8601 }
  end

  def start_booking
    get availability_lodge_path(@lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)
    [ booking_params(nonce), nonce ]
  end

  def booking_params(nonce, lodge: @lodge, quoted_total: nil, **overrides)
    {
      lodge_id: lodge.id,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: "bed",
      bed_counts: { "bunk" => "1", "double" => "1" },
      contact_name: "Flow Booker",
      contact_email: "flow@example.com",
      contact_phone: "021 555 0122",
      booking_nonce: nonce,
      quoted_total: quoted_total
    }.merge(overrides).compact
  end

  def hidden_value(name, body)
    body[/name="#{name}"[^>]*value="([^"]+)"/, 1]
  end

  def extract_total(body)
    body[/name="quoted_total"[^>]*value="([\d.]+)"/, 1].to_d
  end

  def create_submitted_booking
    result = BookingCreator.new(
      lodge: @lodge,
      booking_kind: "bed",
      requests: { "bunk" => 1 },
      start_date: START,
      end_date: START + 2,
      contact_name: "Access Booker",
      contact_email: "access@example.com",
      contact_phone: "021 555 0133"
    ).call
    BookingSubmitter.new(result.booking).call
    [ result.raw_token, result.booking ]
  end

  def with_member_credential
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"
    yield
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end
end
