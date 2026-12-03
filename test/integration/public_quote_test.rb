require "test_helper"

class PublicQuoteTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30
  TURBO_STREAM = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @lodge = build_bookable_lodge
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "review returns a turbo stream that replaces the summary" do
    post review_bookings_path, params: booking_params, headers: TURBO_STREAM

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_match(/<turbo-stream action="replace" target="booking-summary"/, response.body)
    assert_match(/name="quoted_total"/, response.body)
    assert_match(/Confirm and hold these beds/, response.body)
  end

  test "review writes no booking state" do
    counts = [ Booking.count, BedAssignment.count, LineItem.count, BookingEvent.count ]

    post review_bookings_path, params: booking_params, headers: TURBO_STREAM

    assert_response :success
    assert_equal counts, [ Booking.count, BedAssignment.count, LineItem.count, BookingEvent.count ]
  end

  test "review ignores contact details" do
    params = booking_params.except(:contact_name, :contact_email, :contact_phone)

    post review_bookings_path, params: params, headers: TURBO_STREAM

    assert_response :success
    assert_match(/Confirm and hold these beds/, response.body)
  end

  test "an invalid mix returns a disabled confirm button and an explanation" do
    post review_bookings_path, params: booking_params(bed_counts: {}), headers: TURBO_STREAM

    assert_response :success
    assert_match(/disabled/, response.body)
    assert_match(/must request at least one bed/, response.body)
  end

  test "members and guests receive different quotes for the same mix" do
    post review_bookings_path, params: booking_params, headers: TURBO_STREAM
    guest_total = extract_total(response.body)

    with_member_credential do
      post member_verify_path, params: { credential: "s3cret" }
      post review_bookings_path,
           params: booking_params(member_work_party_credits: "6", quoted_total: nil),
           headers: TURBO_STREAM

      assert_response :success
      member_total = extract_total(response.body)

      assert_operator member_total, :<, guest_total
    end
  end

  private

  def booking_params(**overrides)
    {
      lodge_id: @lodge.id,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: "bed",
      party_size: "2",
      bed_counts: { "bunk" => "1", "double" => "1" },
      contact_name: "Quote Booker",
      contact_email: "quote@example.com",
      contact_phone: "021 555 0111"
    }.merge(overrides).compact
  end

  def extract_total(body)
    body[/name="quoted_total"[^>]*value="([\d.]+)"/, 1].to_d
  end

  def with_member_credential
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"
    yield
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end
end
