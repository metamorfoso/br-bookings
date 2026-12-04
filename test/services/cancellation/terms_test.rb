require "test_helper"

class Cancellation::TermsTest < ActiveSupport::TestCase
  TODAY = Date.new(2026, 12, 2)

  setup do
    @lodge = build_bookable_lodge
  end

  test "returns chronological refund windows with concrete deadlines" do
    start_date = TODAY + 20

    terms = Cancellation::Terms.new(
      lodge: @lodge,
      start_date: start_date,
      as_of: TODAY
    ).call

    assert_equal [ 100, 50, 0 ], terms.map(&:refund_percentage)
    assert_equal(
      [ start_date - 20, start_date - 13, start_date - 6 ],
      terms.map(&:first_cancel_date)
    )
    assert_equal(
      [ start_date - 14, start_date - 7, start_date ],
      terms.map(&:last_cancel_date)
    )
  end

  test "a stay inside the no-refund window shows only that window" do
    start_date = TODAY + 3

    terms = Cancellation::Terms.new(
      lodge: @lodge,
      start_date: start_date,
      as_of: TODAY
    ).call

    assert_equal 1, terms.size
    assert_equal 0, terms.first.refund_percentage
    assert_equal TODAY, terms.first.first_cancel_date
    assert_equal start_date, terms.first.last_cancel_date
  end

  test "a stay that has already started has no terms" do
    terms = Cancellation::Terms.new(
      lodge: @lodge,
      start_date: TODAY - 1,
      as_of: TODAY
    ).call

    assert_empty terms
  end

  test "no configured rules returns an unavailable entry" do
    CancellationPolicyRule.delete_all

    terms = Cancellation::Terms.new(
      lodge: @lodge,
      start_date: TODAY + 20,
      as_of: TODAY
    ).call

    assert_equal 1, terms.size
    assert_nil terms.first.refund_percentage
  end
end
