module Cancellation
  # The computed cancellation outcome (domain §3.15, §4.7).
  #
  # A value object: `RefundCalculator` builds it, `Preview` returns it to
  # the UI, and `SnapshotBuilder` / `BookingCanceller` read it. It writes
  # nothing.
  Refund = Struct.new(
    :booking,
    :rule,
    :matched_via,
    :days_until_check_in,
    :computed_refund_pct,
    :actual_refund_pct,
    :computed_refund_amount,
    :actual_refund_amount,
    :timing,
    :explanation,
    :override_reason,
    keyword_init: true
  ) do
    # True only when a refund Payment should be written. A zero refund is
    # not a ledger entry.
    def refund_due?
      actual_refund_amount.positive?
    end

    # True when the admin's decision differs from the matched rule.
    def overridden?
      computed_refund_pct != actual_refund_pct
    end

    # True when the booking never reached confirmed, so no money moved.
    def no_payment_taken?
      timing == :no_payment_taken
    end

    # True when no policy rule matched (an admin may still override).
    def no_rule_matched?
      matched_via == "none"
    end
  end
end
