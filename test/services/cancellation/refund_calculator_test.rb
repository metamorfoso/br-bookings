require "test_helper"

class Cancellation::RefundCalculatorTest < ActiveSupport::TestCase
  setup do
    CancellationPolicyRule.delete_all
    @as_of = Date.new(2026, 12, 1)
    @lodge = build_lodge
  end

  test "a confirmed booking with a full-refund rule receives the total" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 100)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    refund = calculate(booking)

    assert_equal BigDecimal("100.00"), refund.actual_refund_amount
    assert_equal BigDecimal("100.00"), refund.computed_refund_amount
    assert_equal BigDecimal("100"), refund.computed_refund_pct
    assert_equal :immediate, refund.timing
    assert_predicate refund, :refund_due?
  end

  test "a half-refund rule halves the total" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    refund = calculate(booking)

    assert_equal BigDecimal("50.00"), refund.actual_refund_amount
    assert_equal BigDecimal("50.00"), refund.computed_refund_amount
  end

  test "a zero-percent rule produces no refund" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 0)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 6)

    refund = calculate(booking)

    assert_equal BigDecimal("0"), refund.actual_refund_amount
    assert_equal :nothing, refund.timing
    refute_predicate refund, :refund_due?
  end

  test "no matching rule produces zero and matched_via none" do
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    refund = calculate(booking)

    assert_equal BigDecimal("0"), refund.actual_refund_amount
    assert_equal "none", refund.matched_via
    assert_predicate refund, :no_rule_matched?
    assert_equal Cancellation::RefundCalculator::NO_RULE_DESCRIPTION, refund.explanation
  end

  test "an admin override changes the actual amount but not the computed amount" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    refund = Cancellation::RefundCalculator.new(
      booking, as_of: @as_of, actual_refund_pct: 75, override_reason: "Goodwill"
    ).call

    assert_equal BigDecimal("50"), refund.computed_refund_pct
    assert_equal BigDecimal("75"), refund.actual_refund_pct
    assert_equal BigDecimal("50.00"), refund.computed_refund_amount
    assert_equal BigDecimal("75.00"), refund.actual_refund_amount
    assert_predicate refund, :overridden?
    assert_equal "Goodwill", refund.override_reason
  end

  test "an override rounds half-up to cents" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("33.33"), days: 9)

    refund = calculate(booking)

    # 33.33 × 50% = 16.665 → 16.67
    assert_equal BigDecimal("16.67"), refund.actual_refund_amount
  end

  test "a pending payment booking gets no refund" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :pending_payment, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )

    refund = calculate(booking)

    assert_equal BigDecimal("0"), refund.actual_refund_amount
    assert_equal "not_applicable", refund.matched_via
    assert_equal :no_payment_taken, refund.timing
    assert_predicate refund, :no_payment_taken?
    assert_equal Cancellation::RefundCalculator::NO_PAYMENT_DESCRIPTION, refund.explanation
  end

  test "a pending approval booking gets no refund" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :pending_admin_approval, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )

    refund = calculate(booking)

    assert_equal BigDecimal("0"), refund.actual_refund_amount
    assert_equal :no_payment_taken, refund.timing
  end

  test "a pending booking cannot be overridden" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :pending_payment, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )

    assert_raises(RefundOverrideNotPermitted) do
      Cancellation::RefundCalculator.new(booking, as_of: @as_of, actual_refund_pct: 10).call
    end
  end

  test "a confirmed booking with no charge is a data-integrity error" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :confirmed, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )

    assert_raises(NoChargeToRefund) { calculate(booking) }
  end

  test "a failed charge does not count as a charge" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :confirmed, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )
    build_charge(booking: booking, status: "failed")

    assert_raises(NoChargeToRefund) { calculate(booking) }
  end

  test "a succeeded charge counts" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :confirmed, start_date: @as_of + 9,
      end_date: @as_of + 11, total: BigDecimal("100.00")
    )
    build_charge(booking: booking, status: "succeeded")

    assert_equal BigDecimal("0"), calculate(booking).actual_refund_amount
  end

  test "a 100% refund never exceeds the booking total" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 100)
    booking = confirmed_booking(total: BigDecimal("123.45"), days: 9)

    assert_equal BigDecimal("123.45"), calculate(booking).actual_refund_amount
  end

  test "percentages are BigDecimal values" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    refund = calculate(booking)

    assert_kind_of BigDecimal, refund.computed_refund_pct
    assert_kind_of BigDecimal, refund.actual_refund_pct
    assert_kind_of BigDecimal, refund.actual_refund_amount
  end

  test "the preview refuses a draft" do
    booking = build_submitted_booking(lodge: @lodge, status: :draft, start_date: @as_of + 9,
                                      end_date: @as_of + 11)

    assert_raises(CancellationNotAllowed) do
      Cancellation::Preview.new(booking, as_of: @as_of).call
    end
  end

  test "the preview exposes the same figures as the calculator" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"), days: 9)

    preview = Cancellation::Preview.new(booking, as_of: @as_of).call

    assert_equal BigDecimal("50.00"), preview.actual_refund_amount
    assert_equal "Test cancellation rule", preview.explanation
  end

  test "the preview refuses a booking whose stay has started" do
    booking = build_submitted_booking(
      lodge: @lodge, status: :pending_payment, start_date: @as_of - 1,
      end_date: @as_of + 1
    )

    assert_raises(CancellationDeadlinePassed) do
      Cancellation::Preview.new(booking, as_of: @as_of).call
    end
  end

  private

  def calculate(booking)
    Cancellation::RefundCalculator.new(booking, as_of: @as_of).call
  end

  def confirmed_booking(total:, days:)
    start = @as_of + days
    build_confirmed_booking(
      lodge: @lodge, total: total, start_date: start, end_date: start + 2
    )
  end
end
