require "application_system_test_case"

class RoomBookingFlowTest < ApplicationSystemTestCase
  START = Time.zone.today + 30

  setup do
    @original_queue_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :inline

    @lodge = build_bookable_lodge(
      name: "E2E Room Lodge",
      allows_bed_target: true,
      allows_room_target: true
    )
    build_bed(lodge: @lodge, kind: "bunk")
    @room = build_room(lodge: @lodge, name: "Sunny Room")
    build_pricing_table(
      lodge: @lodge,
      cells: {
        "bed" => { "weekday" => 70.0, "saturday" => 80.0 },
        "room" => { "weekday" => 140.0, "saturday" => 160.0 }
      }
    )
  end

  test "a guest chooses and books a room" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601
    )

    assert_text "E2E Room Lodge"
    assert_text "A room"
    choose "A room"
    assert_selector "input[name='room_id'][value='#{@room.id}']:checked"
    assert_text "2 nights, 1 room (Sunny Room)."
    assert_selector "[data-booking-quote-target='confirm']:not([disabled])"

    fill_in "Name", with: "E2E Room Guest"
    fill_in "Email", with: "room@example.com"
    fill_in "Phone", with: "021 555 0199"

    click_button "Go to payment"

    assert_current_path stub_booking_payment_path, ignore_query: true
    booking = Booking.order(:created_at).last
    assert_predicate booking, :pending_payment?
    assert booking.room?
    assert_equal @room, booking.room
    assert_equal 2, booking.room_assignments.count
    assert_equal 0, booking.bed_assignments.count
    assert_operator booking.total, :>, 0

    click_button "Pay now (test)"

    assert_text "Your booking is confirmed."
    assert_text booking.reference
    assert_text "Sunny Room"
    assert_predicate booking.reload, :confirmed?
  end

  teardown do
    ActiveJob::Base.queue_adapter = @original_queue_adapter
  end
end
