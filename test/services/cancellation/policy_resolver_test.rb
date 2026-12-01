require "test_helper"

class Cancellation::PolicyResolverTest < ActiveSupport::TestCase
  setup do
    # Start from a clean rule table so each test's specificity and date
    # boundaries are unambiguous. The reference seeds are restored by the
    # per-test transaction rollback.
    CancellationPolicyRule.delete_all

    @as_of = Date.new(2026, 12, 1)
    @lodge = build_lodge
    @full = build_cancellation_rule(name: "Full", days_before_check_in_min: 14,
                                    refund_percentage: 100)
    @half = build_cancellation_rule(name: "Half", days_before_check_in_min: 7,
                                    days_before_check_in_max: 14,
                                    refund_percentage: 50)
    @none = build_cancellation_rule(name: "None", days_before_check_in_min: 0,
                                    days_before_check_in_max: 7,
                                    refund_percentage: 0)
  end

  test "exactly 14 days matches the full-refund rule" do
    assert_equal @full, resolve(booking_starting_in(14))
  end

  test "13 days matches the half-refund rule" do
    assert_equal @half, resolve(booking_starting_in(13))
  end

  test "exactly 7 days matches the half-refund rule" do
    assert_equal @half, resolve(booking_starting_in(7))
  end

  test "6 days matches the no-refund rule" do
    assert_equal @none, resolve(booking_starting_in(6))
  end

  test "15 or more days matches the full-refund rule" do
    assert_equal @full, resolve(booking_starting_in(30))
  end

  test "the check-in day is day zero and still resolves a rule" do
    assert_equal @none, resolve(booking_starting_in(0))
  end

  test "a day after check-in matches no rule" do
    assert_nil resolve(booking_starting_in(-1))
  end

  test "an inactive rule is ignored" do
    @none.update!(active: false)

    assert_nil resolve(booking_starting_in(6))
  end

  test "a rule that has not started yet is ignored" do
    @none.update!(valid_from: @as_of + 1)

    assert_nil resolve(booking_starting_in(6))
  end

  test "an expired rule is ignored" do
    @none.update!(valid_to: @as_of - 1)

    assert_nil resolve(booking_starting_in(6))
  end

  test "a lodge-scoped rule beats the global rule" do
    scoped = build_cancellation_rule(name: "Lodge", days_before_check_in_min: 0,
                                      refund_percentage: 75, lodge: @lodge)

    assert_equal scoped, resolve(booking_starting_in(1))
  end

  test "a lodge and type scoped rule beats a lodge-only rule" do
    type = build_accommodation_type(code: "self_catered")
    lodge_only = build_cancellation_rule(name: "Lodge only", days_before_check_in_min: 0,
                                          refund_percentage: 60, lodge: @lodge)
    both = build_cancellation_rule(name: "Lodge and type", days_before_check_in_min: 0,
                                    refund_percentage: 70, lodge: @lodge,
                                    accommodation_type: type)
    booking = booking_starting_in(1, accommodation_type: type)

    assert_equal both, resolve(booking)
    assert_equal "per_lodge_and_type", resolver(booking).matched_via(both)
    assert_equal "per_lodge", resolver(booking).matched_via(lodge_only)
  end

  test "a type-only rule applies to a booking of that type" do
    type = build_accommodation_type(code: "self_catered")
    rule = build_cancellation_rule(name: "Type", days_before_check_in_min: 0,
                                    refund_percentage: 40, accommodation_type: type)
    booking = booking_starting_in(1, accommodation_type: type)

    assert_equal rule, resolve(booking)
    assert_equal "per_type", resolver(booking).matched_via(rule)
  end

  test "a type rule does not apply to a booking with no type" do
    type = build_accommodation_type(code: "self_catered")
    build_cancellation_rule(name: "Type", days_before_check_in_min: 0,
                            refund_percentage: 40, accommodation_type: type)

    # The global no-refund rule covers 6 days; the type rule cannot.
    assert_equal @none, resolve(booking_starting_in(6))
  end

  test "a rule for another lodge does not apply" do
    other = build_lodge
    build_cancellation_rule(name: "Other lodge", days_before_check_in_min: 0,
                            refund_percentage: 40, lodge: other)

    assert_equal @none, resolve(booking_starting_in(6))
  end

  test "priority breaks a tie within the same specificity and minimum" do
    first = build_cancellation_rule(name: "First", days_before_check_in_min: 10,
                                     refund_percentage: 30, priority: 1)
    second = build_cancellation_rule(name: "Second", days_before_check_in_min: 10,
                                     refund_percentage: 20, priority: 2)

    assert_equal first, resolve(booking_starting_in(10))
    assert_equal 30, resolver(booking_starting_in(10)).call.refund_percentage.to_i
    assert_equal second, CancellationPolicyRule.by_specificity.where(
      days_before_check_in_min: 10
    ).last
  end

  test "matched_via names the global default" do
    assert_equal "default", resolver(booking_starting_in(6)).matched_via(@none)
  end

  test "matched_via is none when no rule matches" do
    assert_equal "none", resolver(booking_starting_in(-1)).matched_via(nil)
  end

  test "today is read in the app time zone, not UTC" do
    travel_to Time.utc(2026, 12, 1, 23, 30) do
      # Auckland is UTC+13 in December, so this is already 2 December
      # locally.
      resolver = Cancellation::PolicyResolver.new(@lodge)
      assert_equal Date.new(2026, 12, 2), resolver.on
    end
  end

  private

  def resolve(booking)
    resolver(booking).call
  end

  def resolver(booking, on: @as_of)
    Cancellation::PolicyResolver.new(booking, on: on)
  end

  def booking_starting_in(days, accommodation_type: nil)
    start = @as_of + days
    build_booking(lodge: @lodge, accommodation_type: accommodation_type,
                  start_date: start, end_date: start + 2)
  end
end
