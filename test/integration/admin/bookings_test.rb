require "test_helper"

class Admin::BookingsTest < ActionDispatch::IntegrationTest
  setup do
    @lodge = build_bookable_lodge
    build_bed(lodge: @lodge, kind: "bunk", label: "Bunk 1")
    sign_in_admin
  end

  test "the index excludes drafts and shows submitted bookings" do
    draft = build_booking(lodge: @lodge)
    pending = pending_booking

    get admin_bookings_path

    assert_response :success
    assert_includes response.body, pending.reference
    assert_not_includes response.body, draft.reference
  end

  test "the show page renders the booking and its panels" do
    booking = pending_booking

    get admin_booking_path(booking)

    assert_response :success
    assert_includes response.body, booking.reference
    assert_includes response.body, "Guest"
    assert_includes response.body, "Pricing"
    assert_includes response.body, "Audit trail"
  end

  test "the show page renders a member booking with credits" do
    booking = pending_booking
    booking.update!(is_member_booking: true)
    booking.credit_claims.create!(bed_count: booking.bed_count, credits: 6)

    get admin_booking_path(booking)

    assert_response :success
    assert_includes response.body, "Member booking"
    assert_includes response.body, "6 credits"
  end

  # A priced booking carries a version-2 discount snapshot, which is the shape
  # the unpriced bookings above never exercise. This is the case that 500ed in
  # production.
  test "the show page renders a priced member booking" do
    build_pricing_table(lodge: @lodge)
    bed = build_bed(lodge: @lodge, kind: "bunk", label: "Bunk 2")
    booking = build_priced_booking(
      lodge: @lodge,
      beds: [ bed ],
      is_member_booking: true,
      member_work_party_credits: 6,
      start_date: Time.zone.today + 30,
      end_date: Time.zone.today + 32
    )

    get admin_booking_path(booking)

    assert_response :success
    assert_includes response.body, "Member tier"
    assert_includes response.body, "6 days work party"
  end

  # An unreadable snapshot degrades the panel instead of the page. The data is
  # still wrong, so it is logged at error level, but the admin can keep working.
  test "the show page degrades when the pricing snapshot cannot be read" do
    booking = build_booking(
      lodge: @lodge,
      pricing_snapshot: pricing_snapshot_payload,
      pricing_snapshot_version: 99,
      discount_snapshot: discount_snapshot_v2_payload,
      discount_snapshot_version: 2
    )

    get admin_booking_path(booking)

    assert_response :success
    assert_includes response.body, "pricing details could not be read"
  end

  test "the show page degrades when the discount snapshot cannot be read" do
    booking = build_booking(
      lodge: @lodge,
      pricing_snapshot: pricing_snapshot_payload,
      pricing_snapshot_version: 1,
      discount_snapshot: discount_snapshot_v2_payload,
      discount_snapshot_version: 99
    )

    get admin_booking_path(booking)

    assert_response :success
    assert_includes response.body, "pricing details could not be read"
  end

  # A reader that raises mid-render, the way the missing tier reader did, is
  # caught at the panel boundary. The page still loads and the log names it.
  test "a snapshot that raises while rendering does not take down the page" do
    broken = Class.new(Snapshots::PricingSnapshotV1) do
      def nights
        raise NoMethodError, "undefined method 'tier_display_name'"
      end
    end

    original = Snapshots::PricingSnapshot.method(:versions)
    Snapshots::PricingSnapshot.define_singleton_method(:versions) { { 1 => broken } }
    begin
      booking = build_booking(
        lodge: @lodge,
        pricing_snapshot: pricing_snapshot_payload,
        pricing_snapshot_version: 1
      )

      get admin_booking_path(booking)

      assert_response :success
      assert_includes response.body, "pricing details could not be read"
    ensure
      Snapshots::PricingSnapshot.define_singleton_method(:versions, original)
    end
  end

  test "recording a manual payment confirms the booking" do
    booking = pending_booking

    post record_payment_admin_booking_path(booking),
         params: { amount: "100.00", received_on: Time.zone.today, bank_reference: "TRF-1" }

    assert_redirected_to admin_booking_path(booking)
    assert booking.reload.confirmed?
    payment = booking.applied_charge
    assert_equal "manual", payment.processor
    assert_equal "TRF-1", payment.external_id
  end

  test "marking a payment as not received releases the beds" do
    booking = pending_booking
    bed = @lodge.beds.first
    BedAssignment.create!(booking: booking, bed: bed, night_date: booking.start_date)

    post mark_unpaid_admin_booking_path(booking),
         params: { reason: "No payment received", notes: "Called the guest" }

    assert_redirected_to admin_booking_path(booking)
    assert booking.reload.abandoned?
    assert_equal 0, booking.bed_assignments.count
    assert booking.booking_events.exists?(event_type: :payment_failed)
  end

  test "cancelling a confirmed booking writes the cancellation and refund" do
    booking = build_confirmed_booking(lodge: @lodge, total: BigDecimal("100.00"))
    preview = Cancellation::Preview.new(booking).call

    post preview_cancel_admin_booking_path(booking),
         params: {
           reason: "admin_cancelled",
           explanation: "Club maintenance"
         }

    assert_response :success
    assert_includes response.body, "Confirm cancellation"
    assert booking.reload.confirmed?

    post cancel_admin_booking_path(booking),
         params: {
           reason: "admin_cancelled",
           explanation: "Club maintenance",
           expected_refund_amount: preview.actual_refund_amount.to_s("F")
         }

    assert_redirected_to admin_booking_path(booking)
    assert booking.reload.cancelled?
    assert booking.booking_cancellation.present?
    assert_equal "admin", booking.booking_cancellation.cancelled_by_kind
    assert booking.payments.refunds.exists?
  end

  test "an admin override is recalculated and then confirmed with the override-aware amount" do
    booking = build_confirmed_booking(lodge: @lodge, total: BigDecimal("100.00"))

    post preview_cancel_admin_booking_path(booking),
         params: {
           reason: "admin_cancelled",
           explanation: "Goodwill",
           actual_refund_pct: "75",
           override_reason: "Goodwill"
         }

    assert_response :success
    assert_includes response.body, "Refund now"
    expected = css_select("input[name='expected_refund_amount']").first["value"]
    assert_equal BigDecimal("75.00"), BigDecimal(expected)
    assert booking.reload.confirmed?

    post cancel_admin_booking_path(booking),
         params: {
           reason: "admin_cancelled",
           explanation: "Goodwill",
           actual_refund_pct: "75",
           override_reason: "Goodwill",
           expected_refund_amount: expected
         }

    assert_redirected_to admin_booking_path(booking)
    booking.reload
    assert booking.cancelled?
    assert_equal BigDecimal("75"), booking.booking_cancellation.actual_refund_pct
    assert_equal BigDecimal("-75.00"), booking.payments.refunds.last.amount
  end

  test "an override without a reason is refused before confirmation" do
    booking = build_confirmed_booking(lodge: @lodge, total: BigDecimal("100.00"))

    post preview_cancel_admin_booking_path(booking),
         params: { reason: "admin_cancelled", actual_refund_pct: "75" }

    assert_response :unprocessable_entity
    assert_includes response.body, "An override reason is required"
    assert booking.reload.confirmed?
  end

  test "a stale expected amount re-renders confirmation with the current figure" do
    booking = build_confirmed_booking(lodge: @lodge, total: BigDecimal("100.00"))

    post cancel_admin_booking_path(booking),
         params: {
           reason: "admin_cancelled",
           actual_refund_pct: "75",
           override_reason: "Goodwill",
           expected_refund_amount: "100.00"
         }

    assert_response :unprocessable_entity
    assert_includes response.body, "Confirm cancellation"
    expected = css_select("input[name='expected_refund_amount']").first["value"]
    assert_equal BigDecimal("75.00"), BigDecimal(expected)
    assert booking.reload.confirmed?
  end

  test "re-sending the access link rotates the token" do
    booking = pending_booking
    before = booking.confirmation_token_hash

    post resend_link_admin_booking_path(booking)

    assert_redirected_to admin_booking_path(booking)
    assert_not_equal before, booking.reload.confirmation_token_hash
    assert_includes flash[:notice], "New access link"
  end

  test "an admin can correct contact details" do
    booking = pending_booking

    patch update_contact_admin_booking_path(booking),
          params: { contact_name: "New Name", contact_email: "new@example.com",
                    contact_phone: "021 000 0000", special_notes: "Late arrival" }

    assert_redirected_to admin_booking_path(booking)
    assert_equal "New Name", booking.reload.contact_name
    event = booking.booking_events.of_type(:contact_details_changed).last
    assert_equal "admin", event.actor_kind
  end

  test "an ended confirmed booking can be completed" do
    today = Time.zone.today
    booking = build_submitted_booking(
      lodge: @lodge, status: :confirmed, start_date: today - 5, end_date: today - 1
    )

    post complete_admin_booking_path(booking)

    assert_redirected_to admin_booking_path(booking)
    assert booking.reload.completed?
  end

  private

  def pending_booking
    build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
  end
end
