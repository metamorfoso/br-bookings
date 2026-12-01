require "test_helper"

class Cancellation::SnapshotBuilderTest < ActiveSupport::TestCase
  setup do
    CancellationPolicyRule.delete_all
    @as_of = Date.new(2026, 12, 1)
    @lodge = build_lodge
  end

  test "builds exactly the documented keys" do
    payload = snapshot_for(rule: rule, total: BigDecimal("100.00"), days: 9)

    assert_equal Snapshots::CancellationPolicySnapshotV1::REQUIRED_KEYS.sort,
                 payload.keys.sort
  end

  test "copies the matched rule fields verbatim" do
    policy = rule
    payload = snapshot_for(rule: policy, total: BigDecimal("100.00"), days: 9)

    assert_equal policy.id, payload["applied_rule_id"]
    assert_equal policy.name, payload["applied_rule_name"]
    assert_equal policy.description, payload["applied_rule_description"]
    assert_equal "default", payload["matched_via"]
    assert_equal 9, payload["days_until_check_in"]
  end

  test "a no-rule payload uses none and synthetic copy" do
    payload = snapshot_for(rule: nil, total: BigDecimal("100.00"), days: 9)

    assert_nil payload["applied_rule_id"]
    assert_equal "No rule matched", payload["applied_rule_name"]
    assert_equal Cancellation::RefundCalculator::NO_RULE_DESCRIPTION,
                 payload["applied_rule_description"]
    assert_equal "none", payload["matched_via"]
  end

  test "a no-payment payload uses not_applicable and synthetic copy" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :pending_payment, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )
    refund = Cancellation::RefundCalculator.new(booking, as_of: @as_of).call
    payload = Cancellation::SnapshotBuilder.new(refund).call

    assert_nil payload["applied_rule_id"]
    assert_equal "No payment taken", payload["applied_rule_name"]
    assert_equal Cancellation::RefundCalculator::NO_PAYMENT_DESCRIPTION,
                 payload["applied_rule_description"]
    assert_equal "not_applicable", payload["matched_via"]
  end

  test "amounts are two-decimal strings" do
    payload = snapshot_for(rule: rule(refund_percentage: 50), total: BigDecimal("100.00"), days: 9)

    assert_equal "50.00", payload["refund_amount"]
    assert_kind_of String, payload["refund_amount"]
  end

  test "percentages are JSON numbers" do
    payload = snapshot_for(rule: rule(refund_percentage: 50), total: BigDecimal("100.00"), days: 9)

    assert_equal 50.0, payload["computed_refund_pct"]
    assert_equal 50.0, payload["actual_refund_pct"]
    assert_kind_of Float, payload["computed_refund_pct"]
  end

  test "days until check-in is an integer" do
    payload = snapshot_for(rule: rule, total: BigDecimal("100.00"), days: 9)

    assert_equal 9, payload["days_until_check_in"]
    assert_kind_of Integer, payload["days_until_check_in"]
  end

  test "an override reason is preserved" do
    refund = refund_for(rule: rule(refund_percentage: 50), total: BigDecimal("100.00"),
                        days: 9, actual_refund_pct: 75, override_reason: "Goodwill")
    payload = Cancellation::SnapshotBuilder.new(refund).call

    assert_equal "Goodwill", payload["override_reason"]
    assert_equal 50.0, payload["computed_refund_pct"]
    assert_equal 75.0, payload["actual_refund_pct"]
  end

  test "a nil rule id is allowed" do
    payload = snapshot_for(rule: nil, total: BigDecimal("100.00"), days: 9)

    assert_nil payload["applied_rule_id"]

    snapshot = Snapshots::CancellationPolicySnapshot.from_h(payload, version: 1)

    assert_equal BigDecimal("0.00"), snapshot.refund_amount
  end

  test "every payload round-trips through the versioned reader" do
    payload = snapshot_for(rule: rule, total: BigDecimal("100.00"), days: 9)

    snapshot = Snapshots::CancellationPolicySnapshot.from_h(payload, version: 1)

    assert_equal BigDecimal("100.00"), snapshot.refund_amount
    assert_equal 9, snapshot.days_until_check_in
    assert_not_predicate snapshot, :overridden?
  end

  private

  def rule(refund_percentage: 100)
    build_cancellation_rule(days_before_check_in_min: 0,
                            refund_percentage: refund_percentage)
  end

  def snapshot_for(rule:, total:, days:)
    Cancellation::SnapshotBuilder.new(
      refund_for(rule: rule, total: total, days: days)
    ).call
  end

  def refund_for(rule:, total:, days:, actual_refund_pct: nil, override_reason: nil)
    start = @as_of + days
    booking = build_confirmed_booking(
      lodge: @lodge, total: total, start_date: start, end_date: start + 2
    )
    Cancellation::RefundCalculator.new(
      booking, as_of: @as_of, actual_refund_pct: actual_refund_pct,
      override_reason: override_reason
    ).call
  end
end
