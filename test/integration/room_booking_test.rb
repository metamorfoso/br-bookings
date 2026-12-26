require "test_helper"

class RoomBookingTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30

  setup do
    @lodge = build_bookable_lodge(allows_bed_target: false, allows_room_target: true)
    @room = build_room(lodge: @lodge, name: "Sunny Room")
    build_pricing_table(
      lodge: @lodge,
      cells: { "room" => { "weekday" => 140.0, "saturday" => 160.0 } }
    )
  end

  test "seeds provide two described bookable demo rooms" do
    rooms = Room.where(name: %w[Family\ Room\ 1 Family\ Room\ 2]).order(:name).to_a
    assert_equal 2, rooms.size
    assert_equal "A family room with a double bed and a double loft bed.", rooms.first.description
    assert_equal "A family room with five bunks.", rooms.last.description
    assert rooms.all?(&:active?)
    assert_equal 1, rooms.map(&:lodge_id).uniq.size

    policy = rooms.first.lodge.effective_policy(Time.zone.today)
    assert policy.allows_room_target?
    table = PricingTable.where(scope_kind: "lodge", scope_id: rooms.first.lodge_id, active: true).first
    assert table.rate_for("room", "weekday").present?
  end

  test "a public guest books a room" do
    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }

    assert_response :success
    assert_select "input[name='booking_kind'][value='room']", count: 1
    assert_select "input[name='room_id'][value='#{@room.id}']"
    assert_select "#booking-summary .price-breakdown"

    nonce = response.body[/name="booking_nonce"[^>]*value="([^"]+)"/, 1]
    total = response.body[/name="quoted_total"[^>]*value="([\d.]+)"/, 1].to_d
    assert_operator total, :>, 0

    post review_bookings_path,
         params: booking_params(nonce, quoted_total: total.to_s),
         headers: { "Accept" => "text/vnd.turbo-stream.html" }
    assert_response :success

    assert_difference -> { Booking.count }, 1 do
      post bookings_path, params: booking_params(nonce, quoted_total: total.to_s)
    end
    assert_response :see_other

    booking = Booking.order(:created_at).last
    assert booking.room?
    assert booking.price_basis_room?
    assert_equal @room, booking.room
    assert_equal 0, booking.bed_count
    assert_equal total, booking.total
    assert_equal 2, booking.room_assignments.count
    assert_equal 0, booking.bed_assignments.count
    assert_equal "room_charge", booking.line_items.first.kind
  end

  test "an unavailable selected room is deselected when dates change" do
    other = build_room(lodge: @lodge, name: "Second Room")
    LodgeClosure.create!(lodge: @lodge, room: @room, date: START, reason: :maintenance)

    get availability_lodge_path(@lodge),
        params: { start_date: START.iso8601, end_date: (START + 2).iso8601,
                  booking_kind: "room", room_id: @room.id }

    assert_response :success
    assert_select "input[name='room_id'][value='#{@room.id}'][disabled]", count: 1
    assert_select "input[name='room_id'][value='#{@room.id}'][checked]", count: 0
    assert_select "input[name='room_id'][value='#{other.id}'][checked]", count: 1
  end

  test "an inactive room is not offered or bookable" do
    @room.update!(active: false)

    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }

    assert_response :success
    assert_select "input[name='room_id']", count: 0
    assert_select "#booking-summary .price-breakdown", count: 0
  end

  test "a closed room is not offered for those dates" do
    LodgeClosure.create!(lodge: @lodge, room: @room, date: START, reason: :maintenance)

    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }

    assert_response :success
    assert_select "input[name='room_id'][disabled]"
    assert_select "#booking-summary .price-breakdown", count: 0
  end

  test "admin can create, deactivate, and black out a room" do
    sign_in_admin
    get new_admin_room_path
    assert_response :success
    get new_admin_pricing_table_path
    assert_response :success
    get new_admin_closure_path(lodge_id: @lodge.id, scope: "room")
    assert_response :success
    post admin_rooms_path, params: { room: { lodge_id: @lodge.id, name: "Bunk room 2", active: "1" } }
    room = @lodge.rooms.find_by!(name: "Bunk room 2")
    assert_redirected_to admin_rooms_path(lodge_id: @lodge.id)

    patch admin_room_path(room), params: { room: { active: "0" } }
    assert_not room.reload.active?

    first = START
    last = START + 1
    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "room", room_id: @room.id,
                   first_night: first, last_night: last, reason: "maintenance" }
    assert_redirected_to admin_closures_path(lodge_id: @lodge.id)
    assert_equal 2, LodgeClosure.where(lodge_id: @lodge.id, room_id: @room.id).count
    assert LodgeClosure.where(lodge_id: @lodge.id, room_id: @room.id).all? { |c| c.bed_id.nil? }
  end

  test "a room booking releases its room on cancel" do
    result = BookingCreator.new(
      lodge: @lodge, booking_kind: "room", room: @room,
      start_date: START, end_date: START + 2,
      contact_name: "Room Guest", contact_email: "room@example.com", contact_phone: "021 555 0100"
    ).call
    booking = BookingSubmitter.new(result.booking).call
    assert_equal 2, booking.room_assignments.count

    BookingReleaser.new(booking).cancel!

    assert_equal 0, booking.room_assignments.count
    assert booking.booking_events.exists?(event_type: :rooms_released)
  end

  private

  def booking_params(nonce, quoted_total:)
    {
      lodge_id: @lodge.id,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: "room",
      room_id: @room.id,
      contact_name: "Room Guest",
      contact_email: "room@example.com",
      contact_phone: "021 555 0122",
      booking_nonce: nonce,
      quoted_total: quoted_total
    }
  end
end
