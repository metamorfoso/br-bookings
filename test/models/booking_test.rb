require "test_helper"

class BookingTest < ActiveSupport::TestCase
  # --- Email normalisation (domain §7.0) ---------------------------------

  test "contact email is trimmed and lowercased" do
    booking = build_booking(contact_email: "  Alice@Example.COM  ")

    assert_equal "alice@example.com", booking.contact_email
  end

  test "contact email is required" do
    booking = new_booking(contact_email: "   ")

    assert_not booking.valid?
    assert_includes booking.errors[:contact_email], "can't be blank"
  end

  test "contact email is not unique" do
    build_booking(contact_email: "same@example.com")
    second = build_booking(contact_email: "same@example.com")

    assert second.valid?, "one person may hold multiple bookings (domain §7.0)"
  end

  # --- Nights (domain §3.9) ----------------------------------------------

  test "nights is the difference between start and end date" do
    booking = build_booking(start_date: Date.new(2025, 12, 1), end_date: Date.new(2025, 12, 4))

    assert_equal 3, booking.nights
  end

  test "end date is exclusive" do
    booking = build_booking(start_date: Date.new(2025, 12, 1), end_date: Date.new(2025, 12, 2))

    assert_equal 1, booking.nights
    assert_equal [ Date.new(2025, 12, 1) ], booking.night_dates
  end

  test "end date must be after start date" do
    booking = new_booking(start_date: Date.new(2025, 12, 1), end_date: Date.new(2025, 12, 1))

    assert_not booking.valid?
    assert_includes booking.errors[:end_date], "must be after start_date"
  end

  # --- Enum mappings (stack §4.2) -----------------------------------------

  test "status enum maps the documented integers" do
    expected = {
      "draft" => 0,
      "pending_payment" => 1,
      "pending_admin_approval" => 2,
      "confirmed" => 3,
      "completed" => 4,
      "cancelled" => 5,
      "abandoned" => 6
    }

    assert_equal expected, Booking.statuses
  end

  test "status is persisted as an integer" do
    booking = build_booking(status: :confirmed)

    assert_equal "confirmed", booking.reload.status
  end

  test "target kind and price basis are restricted to the documented set" do
    assert_equal %w[bed room lodge], Booking::TARGET_KINDS
    assert_equal %w[bed room lodge], Booking::PRICE_BASES

    booking = new_booking

    # The price basis is an integer-backed Rails enum, so an unknown value
    # is rejected at assignment time rather than at validation time.
    assert_raises ArgumentError do
      booking.price_basis = "tent"
    end

    booking.target_kind = "tent"

    assert_not booking.valid?
    assert_includes booking.errors[:target_kind], "is not included in the list"
  end

  test "price basis is stored separately from target kind" do
    # A room sold as a unit but priced per bed is expressible without a
    # schema change (domain §3.9).
    room = build_room
    booking = build_booking(target_kind: "room", target_id: room.id, price_basis: "bed", room: room)

    assert_equal "room", booking.target_kind
    assert_equal "bed", booking.price_basis
  end

  # --- AASM state machine (domain §4) ------------------------------------

  test "a transition persists the new state" do
    booking = build_booking

    booking.submit

    assert_equal "pending_payment", booking.reload.status
  end

  test "a transition that is not permitted raises and leaves the state alone" do
    booking = build_booking

    assert_raises AASM::InvalidTransition do
      booking.confirm
    end

    assert_equal "draft", booking.reload.status
  end

  test "the bed-level flow reaches confirmed" do
    booking = build_booking

    assert booking.draft?
    assert booking.submit
    assert booking.pending_payment?
    assert booking.confirm
    assert booking.confirmed?
    assert booking.complete
    assert booking.completed?
  end

  test "the whole-target flow goes through admin approval" do
    booking = build_booking

    assert booking.submit_for_approval
    assert booking.pending_admin_approval?
    assert booking.approve
    assert booking.pending_payment?
    assert booking.confirm
    assert booking.confirmed?
  end

  test "an admin can decline a pending approval" do
    booking = build_booking
    booking.submit_for_approval

    assert booking.decline
    assert booking.cancelled?
  end

  test "cancel is permitted from every cancellable state" do
    %i[draft pending_payment pending_admin_approval confirmed].each do |from|
      booking = build_booking
      booking.update!(status: from)

      assert booking.cancel, "expected cancel to be permitted from #{from}"
      assert booking.cancelled?
    end
  end

  test "cancel is not permitted from completed, abandoned or cancelled" do
    %i[completed abandoned cancelled].each do |from|
      booking = build_booking
      booking.update!(status: from)

      assert_raises AASM::InvalidTransition do
        booking.cancel
      end
      assert_equal from.to_s, booking.reload.status
    end
  end

  test "an invalid transition raises rather than writing a bad state" do
    booking = build_booking

    assert_raises AASM::InvalidTransition do
      booking.confirm
    end

    assert booking.reload.draft?
  end

  test "whiny persistence raises rather than silently writing a bad state" do
    booking = build_booking

    # `whiny_persistence: true` makes AASM raise instead of quietly
    # accepting a state write that no event sanctions.
    assert_raises AASM::InvalidTransition do
      booking.aasm.fire(:confirm)
    end

    assert booking.reload.draft?
  end

  test "fail payment abandons the booking" do
    booking = build_booking
    booking.submit

    assert booking.fail_payment
    assert booking.abandoned?
  end

  test "a cancellation can be reversed back to confirmed" do
    booking = build_booking
    booking.submit
    booking.confirm
    booking.cancel

    assert booking.reverse_cancellation
    assert booking.confirmed?
  end

  # --- Audit append (domain §4.3, §9) ------------------------------------

  test "every transition appends a booking event" do
    booking = build_booking
    booking.submit
    booking.confirm

    event_types = booking.booking_events.reload.order(:created_at).pluck(:event_type)

    assert_equal %w[requested confirmed], event_types
  end

  test "events carry the actor identifier" do    member_booking = build_booking(is_member_booking: true)
    member_booking.submit

    event = member_booking.booking_events.reload.last

    assert_equal "member", event.actor_kind
    assert_equal "shared_member_credential", event.actor_identifier
  end

  test "guest events are attributed to the contact email" do
    guest_booking = build_booking(is_member_booking: false, contact_email: "guest@example.com")
    guest_booking.submit

    event = guest_booking.booking_events.reload.last

    assert_equal "guest", event.actor_kind
    assert_equal "guest@example.com", event.actor_identifier
  end

  test "an attribute change appends an event" do
    booking = build_booking
    booking.update!(party_size: 4)

    event = booking.booking_events.reload.last

    assert_equal "party_size_changed", event.event_type
    assert_equal 1, event.diff_snapshot["party_size"]["old"]
    assert_equal 4, event.diff_snapshot["party_size"]["new"]
  end

  test "a date change appends a dates changed event" do
    booking = build_booking
    booking.update!(start_date: Date.new(2025, 11, 28))

    assert_equal "dates_changed", booking.booking_events.reload.last.event_type
  end

  test "a price basis change appends a price basis changed event" do
    booking = build_booking
    booking.update!(price_basis: "room")

    assert_equal "price_basis_changed", booking.booking_events.reload.last.event_type
  end

  test "a contact email change appends a contact details event with a fingerprint" do
    booking = build_booking(contact_email: "before@example.com")
    booking.update!(contact_email: "after@example.com")

    event = booking.booking_events.reload.last
    diff = event.diff_snapshot["contact_email"]

    assert_equal "contact_details_changed", event.event_type
    assert_not diff.key?("old")
    assert_not diff.key?("new")
    assert diff["changed"]
    assert_match(/\Asha256:[0-9a-f]{64}\z/, diff["fingerprint"])
  end

  test "a transition does not double record the status change" do
    booking = build_booking
    booking.submit

    event_types = booking.booking_events.reload.pluck(:event_type)

    assert_equal 1, event_types.count("requested")
    assert_not_includes event_types, "status_changed"
  end

  # --- Token rotation (domain §3.9, §11.4) -------------------------------

  test "rotate confirmation token stores a hash and returns the raw token" do
    booking = build_booking
    raw = booking.rotate_confirmation_token!

    assert_equal 32, raw.length
    assert_not_equal raw, booking.reload.confirmation_token_hash
    assert_equal Booking.token_hash(raw), booking.confirmation_token_hash
  end

  test "rotation invalidates the previous token" do
    booking = build_booking
    first = booking.rotate_confirmation_token!

    assert_equal booking, Booking.find_by_confirmation_token(first)

    second = booking.rotate_confirmation_token!

    assert_not_equal first, second
    assert_nil Booking.find_by_confirmation_token(first)
    assert_equal booking, Booking.find_by_confirmation_token(second)
  end

  test "rotation records when the token was rotated" do
    booking = build_booking

    assert_nil booking.confirmation_token_rotated_at

    booking.rotate_confirmation_token!

    assert_not_nil booking.reload.confirmation_token_rotated_at
  end

  test "rotation appends a link resent event" do
    booking = build_booking
    booking.rotate_confirmation_token!

    assert_includes booking.booking_events.reload.pluck(:event_type), "link_resent"
  end

  test "a blank token finds nothing" do
    assert_nil Booking.find_by_confirmation_token(nil)
    assert_nil Booking.find_by_confirmation_token("")
  end

  test "a booking with an audit trail cannot be destroyed" do
    booking = build_booking
    booking.submit

    # The audit trail is a compliance record and outlives the booking
    # (domain §9, §10.3).
    assert_not booking.destroy
    assert Booking.exists?(booking.id)
  end

  # --- Snapshot readers (domain §6) ---------------------------------------
  test "the pricing snapshot is parsed against its recorded version" do
    booking = build_booking(pricing_snapshot: pricing_snapshot_payload, pricing_snapshot_version: 1)

    snapshot = booking.pricing_snapshot!

    assert_equal "room", snapshot.price_basis
    assert_equal BigDecimal("182.00"), snapshot.total
    # The stored payload keeps the exact string; the reader parses it to a
    # BigDecimal so no float rounding can creep in.
    assert_equal "182.00", snapshot.raw["total"]
  end

  test "an unknown snapshot version raises rather than yielding nil fields" do
    booking = build_booking(pricing_snapshot: pricing_snapshot_payload, pricing_snapshot_version: 99)

    assert_raises Snapshots::Snapshot::ShapeError do
      booking.pricing_snapshot!
    end
  end

  test "the discount snapshot is parsed against its recorded version" do
    booking = build_booking(discount_snapshot: discount_snapshot_payload)

    snapshot = booking.discount_snapshot!

    assert_equal "RM60", snapshot.tier_code
    assert_equal 30, snapshot.percentage
  end

  test "snapshot version columns default to 1" do
    booking = build_booking

    assert_equal 1, booking.pricing_snapshot_version
    assert_equal 1, booking.discount_snapshot_version
  end
end
