require "test_helper"

# The snapshot value objects enforce the frozen jsonb shapes at the boundary
# (domain §6, stack §4.5). Amounts are strings, and a shape change is a
# version bump rather than a silent drift.
class SnapshotsTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  # --- PricingSnapshot (domain §6.2) --------------------------------------

  test "a well formed pricing snapshot parses" do
    snapshot = Snapshots::PricingSnapshot.from_h(pricing_snapshot_payload, version: 1)

    assert_equal "bed", snapshot.price_basis
    assert_equal "lodge", snapshot.target_kind
    assert_equal 5, snapshot.beds_occupied
    assert_equal [ 1, 1, 1, 1, 2 ], snapshot.bed_capacities
    assert_equal "NZD", snapshot.currency
  end

  test "pricing snapshot amounts are read as decimals" do
    snapshot = Snapshots::PricingSnapshot.from_h(pricing_snapshot_payload, version: 1)

    assert_equal BigDecimal("300.00"), snapshot.subtotal
    assert_equal BigDecimal("182.00"), snapshot.total
    assert_equal BigDecimal("90.00"), snapshot.member_discount_total
    assert_equal BigDecimal("28.00"), snapshot.override_discount_total
  end

  test "a pricing snapshot with a missing key is rejected" do
    payload = pricing_snapshot_payload
    payload.delete("price_basis")

    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::PricingSnapshot.from_h(payload, version: 1)
    end
  end

  test "a pricing snapshot with an unknown key is rejected" do
    payload = pricing_snapshot_payload.merge("surprise" => "value")

    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::PricingSnapshot.from_h(payload, version: 1)
    end
  end

  test "an unknown pricing snapshot version is rejected" do
    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::PricingSnapshot.from_h(pricing_snapshot_payload, version: 99)
    end
  end

  test "the pricing snapshot night breakdown is checked" do
    snapshot = Snapshots::PricingSnapshot.from_h(pricing_snapshot_payload, version: 1)

    nights = snapshot.night_breakdown

    assert_equal 1, nights.size
    assert_equal "saturday", nights.first["night_type"]
    assert_equal "bed_rate", nights.first["base_price_basis"]
    assert_equal "160.00", nights.first["base_price"]
  end

  test "the pricing snapshot version registry holds both readers" do
    assert_equal(
      { 1 => Snapshots::PricingSnapshotV1, 2 => Snapshots::PricingSnapshotV2 },
      Snapshots::PricingSnapshot.versions
    )
  end

  # --- DiscountSnapshot (domain §6.1) -------------------------------------

  test "a well formed discount snapshot parses" do
    snapshot = Snapshots::DiscountSnapshot.from_h(discount_snapshot_payload, version: 1)

    assert_equal "RM60", snapshot.tier_code
    assert_equal "6 days work party", snapshot.tier_display_name
    assert_equal 6, snapshot.claimed_credits
    assert_equal 30, snapshot.percentage
    assert snapshot.rule_was_default
  end

  test "a discount snapshot with a missing key is rejected" do
    payload = discount_snapshot_payload
    payload.delete("tier_code")

    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::DiscountSnapshot.from_h(payload, version: 1)
    end
  end

  test "an unknown discount snapshot version is rejected" do
    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::DiscountSnapshot.from_h(discount_snapshot_payload, version: 7)
    end
  end

  # --- CancellationPolicySnapshot (domain §6.3) ---------------------------

  test "a well formed cancellation policy snapshot parses" do
    snapshot = Snapshots::CancellationPolicySnapshot.from_h(policy_snapshot_payload, version: 1)

    assert_equal "Half refund (7–13 days out)", snapshot.applied_rule_name
    assert_equal "default", snapshot.matched_via
    assert_equal 9, snapshot.days_until_check_in
    assert_equal 50, snapshot.computed_refund_pct
    assert_equal 50, snapshot.actual_refund_pct
    assert_equal BigDecimal("35.00"), snapshot.refund_amount
  end

  test "a cancellation policy snapshot knows when it was overridden" do
    payload = policy_snapshot_payload("actual_refund_pct" => 75, "override_reason" => "goodwill")
    snapshot = Snapshots::CancellationPolicySnapshot.from_h(payload, version: 1)

    assert snapshot.overridden?
    assert_equal "goodwill", snapshot.override_reason
  end

  test "a cancellation policy snapshot that was not overridden knows it" do
    snapshot = Snapshots::CancellationPolicySnapshot.from_h(policy_snapshot_payload, version: 1)

    assert_not snapshot.overridden?
  end

  test "an unknown cancellation policy snapshot version is rejected" do
    assert_raises Snapshots::Snapshot::ShapeError do
      Snapshots::CancellationPolicySnapshot.from_h(policy_snapshot_payload, version: 3)
    end
  end

  # --- The booking-level readers ------------------------------------------

  test "a booking reads its pricing snapshot by the recorded version" do
    booking = build_booking(lodge: @lodge, pricing_snapshot: pricing_snapshot_payload, pricing_snapshot_version: 1)

    assert_equal "bed", booking.pricing_snapshot!.price_basis
  end

  test "a booking raises when its snapshot version has no reader" do
    booking = build_booking(lodge: @lodge, pricing_snapshot: pricing_snapshot_payload, pricing_snapshot_version: 42)

    assert_raises Snapshots::Snapshot::ShapeError do
      booking.pricing_snapshot!
    end
  end

  test "a cancellation reads its policy snapshot by the recorded version" do
    booking = build_booking(lodge: @lodge)
    cancellation = booking.create_booking_cancellation!(
      reason: "guest_requested",
      cancelled_by_kind: "self_service",
      policy_snapshot: policy_snapshot_payload,
      actual_refund_pct: 50,
      actual_refund_amount: BigDecimal("35.00"),
      cancelled_at: Time.current
    )

    assert_equal 50, cancellation.policy_snapshot!.actual_refund_pct
  end

  test "the jsonb payload is untouched by the reader" do
    payload = pricing_snapshot_payload
    original = payload.deep_dup

    Snapshots::PricingSnapshot.from_h(payload, version: 1)

    assert_equal original, payload
  end
end
