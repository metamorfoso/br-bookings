require "test_helper"

class PublicCancellationTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30

  setup do
    @lodge = build_bookable_lodge
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    build_pricing_table(lodge: @lodge)
  end

  test "a pending booking previews no payment and cancels with no refund" do
    token, booking = create_pending_booking

    get booking_path(token)

    assert_response :success
    assert_select "a[href='#{cancel_booking_path(token)}']", text: "Cancel this booking"
    assert_select "form.cancellation-form", count: 0

    get cancel_booking_path(token)

    assert_response :success
    assert_match(/No payment has been taken/, response.body)
    assert_select "form.cancellation-form"
    assert_select ".cancellation-terms"
    assert_select "h2", text: "Cancellation policy"

    assert_difference -> { BookingCancellation.count }, 1 do
      post cancel_booking_path(token),
           params: { expected_refund_amount: "0.00" }
    end

    assert_response :see_other
    assert_equal booking_path(token), URI.parse(response.location).path

    booking.reload
    assert_predicate booking, :cancelled?
    assert_equal 0, booking.bed_assignments.count
    assert_equal 0, booking.payments.count
    assert_nil booking.booking_cancellation.explanation
  end

  test "a confirmed booking refunds the policy amount and releases beds" do
    token, booking = create_pending_booking
    booking.confirm!
    build_charge(booking: booking, amount: booking.total)

    get cancel_booking_path(token)
    assert_match(/refunds/, response.body)
    assert_select "dt", text: "Refund if you cancel now"

    assert_difference -> { Payment.where(kind: "refund").count }, 1 do
      post cancel_booking_path(token),
           params: { expected_refund_amount: booking.total.to_s }
    end

    assert_response :see_other
    booking.reload
    assert_predicate booking, :cancelled?
    assert_equal 0, booking.bed_assignments.count
    refund = booking.payments.find_by(kind: "refund")
    assert_equal(-booking.total, refund.amount)
  end

  test "the public form records an optional cancellation note" do
    token, booking = create_pending_booking

    get cancel_booking_path(token)

    assert_response :success
    assert_select "form.cancellation-form"
    assert_select "select[name='reason']", count: 0
    assert_select "textarea[name='explanation']"

    post cancel_booking_path(token),
         params: { explanation: "Snowed in", expected_refund_amount: "0.00" }

    assert_response :see_other
    booking.reload
    assert_predicate booking, :cancelled?
    assert_equal "guest_requested", booking.booking_cancellation.reason
    assert_equal "Snowed in", booking.booking_cancellation.explanation

    get booking_path(token)
    assert_match(/Note: Snowed in/, response.body)
  end

  test "a changed refund writes nothing and re-displays the new figure" do
    token, booking = create_pending_booking
    booking.confirm!
    build_charge(booking: booking, amount: booking.total)

    assert_no_difference -> { BookingCancellation.count } do
      post cancel_booking_path(token),
           params: { expected_refund_amount: "1.00" }
    end

    assert_response :unprocessable_entity
    assert_predicate booking.reload, :confirmed?
    assert_match(/refund amount changed/i, response.body)
  end

  test "an already cancelled booking cannot be cancelled again" do
    token, = create_pending_booking
    post cancel_booking_path(token),
         params: { expected_refund_amount: "0.00" }

    assert_no_difference -> { BookingCancellation.count } do
      post cancel_booking_path(token),
           params: { expected_refund_amount: "0.00" }
    end

    assert_response :unprocessable_entity
  end

  test "a cancelled access page shows the record and no form" do
    token, = create_pending_booking
    post cancel_booking_path(token),
         params: { expected_refund_amount: "0.00" }

    get booking_path(token)

    assert_response :success
    assert_select "h1", text: "Booking cancelled"
    assert_select ".cancellation-record"
    assert_select "form.cancellation-form", count: 0
    assert_select "a", text: "Cancel this booking", count: 0
    assert_no_match(/cannot be cancelled from cancelled/, response.body)
  end

  test "an abandoned access page shows no form and no state error" do
    token, booking = create_pending_booking
    booking.update!(status: "abandoned")

    get booking_path(token)

    assert_response :success
    assert_select "h1", text: "Hold expired"
    assert_match(/This hold has expired/, response.body)
    assert_select "form.cancellation-form", count: 0
    assert_no_match(/cannot be cancelled from abandoned/, response.body)
  end

  test "a started stay explains that cancellation is closed" do
    token, booking = create_pending_booking
    booking.update_columns(start_date: Time.zone.today - 1, end_date: Time.zone.today + 1)

    get booking_path(token)

    assert_response :success
    assert_match(/Cancellation is closed/, response.body)
    assert_select "form.cancellation-form", count: 0
    assert_select "a", text: "Cancel this booking", count: 0
  end

  private

  def create_pending_booking
    result = BookingCreator.new(
      lodge: @lodge,
      booking_kind: "bed",
      requests: { "bunk" => 1 },
      start_date: START,
      end_date: START + 2,
      contact_name: "Cancel Booker",
      contact_email: "cancel@example.com",
      contact_phone: "021 555 0144"
    ).call
    BookingSubmitter.new(result.booking).call
    [ result.raw_token, result.booking ]
  end
end
