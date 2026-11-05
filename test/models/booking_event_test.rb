require "test_helper"

class BookingEventTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  # --- The PII diff rule (domain §10.2) -----------------------------------

  test "excluded fields record a fingerprint, never the value" do
    diff = BookingEvent.build_diff(
      "contact_email" => [ "old@example.com", "new@example.com" ]
    )

    assert_equal [ "changed", "fingerprint" ], diff["contact_email"].keys.sort
    assert diff["contact_email"]["changed"]
    assert_match(/\Asha256:[0-9a-f]{64}\z/, diff["contact_email"]["fingerprint"])
  end

  test "the fingerprint does not contain the excluded value" do
    diff = BookingEvent.build_diff(
      "contact_email" => [ "old@example.com", "new@example.com" ]
    )

    fingerprint = diff["contact_email"]["fingerprint"]

    assert_not fingerprint.include?("old@example.com")
    assert_not fingerprint.include?("new@example.com")
  end

  test "two different values produce two different fingerprints" do
    first = BookingEvent.fingerprint("one@example.com")
    second = BookingEvent.fingerprint("two@example.com")

    assert_not_equal first, second
  end

  test "the same value produces the same fingerprint" do
    assert_equal BookingEvent.fingerprint("same@example.com"),
                 BookingEvent.fingerprint("same@example.com")
  end

  test "all the excluded fields are fingerprinted" do
    BookingEvent::PII_EXCLUDED_FIELDS.each do |field|
      diff = BookingEvent.build_diff(field => [ "old", "new" ])

      assert_equal [ "changed", "fingerprint" ], diff[field].keys.sort,
                   "expected #{field} to be excluded from the diff"
    end
  end

  test "included business fields record old and new values" do
    included = %w[
      status start_date end_date party_size
      booking_kind lodge_id bed_count price_basis
      is_member_booking member_work_party_credits
      base_price discount_amount total flat_rate_override
    ]

    included.each do |field|
      diff = BookingEvent.build_diff(field => [ "old", "new" ])

      assert_equal [ "new", "old" ], diff[field].keys.sort,
                   "expected #{field} to be included in the diff"
      assert_equal "old", diff[field]["old"]
      assert_equal "new", diff[field]["new"]
    end
  end

  test "a date change is recorded in ISO 8601" do
    diff = BookingEvent.build_diff(
      "start_date" => [ Date.new(2025, 12, 1), Date.new(2025, 12, 2) ]
    )

    assert_equal "2025-12-01", diff["start_date"]["old"]
    assert_equal "2025-12-02", diff["start_date"]["new"]
  end

  test "a decimal change is recorded exactly" do
    diff = BookingEvent.build_diff(
      "total" => [ BigDecimal("182.00"), BigDecimal("90.50") ]
    )

    assert_equal "182.0", diff["total"]["old"]
    assert_equal "90.5", diff["total"]["new"]
  end

  test "a cleared field fingerprints the old value" do
    diff = BookingEvent.build_diff("contact_phone" => [ "021 555 0123", nil ])

    assert diff["contact_phone"]["changed"]
    assert_match(/\Asha256:[0-9a-f]{64}\z/, diff["contact_phone"]["fingerprint"])
  end

  test "a field that was and remains empty produces no fingerprint" do
    diff = BookingEvent.build_diff("contact_phone" => [ nil, nil ])

    assert_not diff["contact_phone"]["changed"]
    assert_not diff["contact_phone"].key?("fingerprint")
  end

  # --- Append-only enforcement (domain §3.13, §9) -------------------------

  test "a persisted event is readonly" do
    event = build_booking(lodge: @lodge).booking_events.create!(
      event_type: "requested", actor_kind: "guest", created_at: Time.current
    )

    assert event.readonly?
  end

  test "an event cannot be destroyed" do
    event = build_booking(lodge: @lodge).booking_events.create!(
      event_type: "requested", actor_kind: "guest", created_at: Time.current
    )

    assert_raises ActiveRecord::ReadOnlyRecord do
      event.destroy
    end

    assert BookingEvent.exists?(event.id)
  end

  test "an event cannot be updated" do
    event = build_booking(lodge: @lodge).booking_events.create!(
      event_type: "requested", actor_kind: "guest", created_at: Time.current
    )

    assert_raises ActiveRecord::ReadOnlyRecord do
      event.update!(notes: "tampered")
    end
  end

  test "the database refuses to update or delete an event" do
    event = build_booking(lodge: @lodge).booking_events.create!(
      event_type: "requested", actor_kind: "guest", created_at: Time.current
    )

    assert_raises ActiveRecord::StatementInvalid do
      BookingEvent.connection.execute(
        "UPDATE booking_events SET notes = 'tampered' WHERE id = '#{event.id}'"
      )
    end

    assert_raises ActiveRecord::StatementInvalid do
      BookingEvent.connection.execute(
        "DELETE FROM booking_events WHERE id = '#{event.id}'"
      )
    end
  end

  # --- Event types and actors (domain §5, §9) ----------------------------

  test "the seeded event type list covers the documented types" do
    %w[
      requested payment_succeeded payment_failed
      admin_approved admin_declined
      confirmed cancelled refund_processed
      cancellation_reversed refund_corrected link_resent
      contact_details_changed dates_changed party_size_changed
      target_changed price_basis_changed
      notes_updated status_changed
      flat_rate_override_applied
      beds_released
      admin_login system_cleanup
    ].each do |event_type|
      assert_includes BookingEvent.event_types.keys, event_type
    end
  end

  test "an unknown event type is rejected at assignment" do
    event = BookingEvent.new(
      booking: build_booking(lodge: @lodge), actor_kind: "system", created_at: Time.current
    )

    assert_raises ArgumentError do
      event.event_type = "teleported"
    end
  end

  test "an unknown actor kind is rejected at assignment" do
    event = BookingEvent.new(
      booking: build_booking(lodge: @lodge), event_type: "requested", created_at: Time.current
    )

    assert_raises ArgumentError do
      event.actor_kind = "robot"
    end
  end
end
