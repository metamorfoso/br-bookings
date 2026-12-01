# The shape of `BookingCancellation.policy_snapshot` as specified in
# domain §6.3.
#
# Both the system's computation *and* the actual decision are preserved, so
# the record remains self-explanatory for audit and dispute resolution even
# if the rule is later reworded or retired.
module Snapshots
  class CancellationPolicySnapshotV1 < Snapshot
    REQUIRED_KEYS = %w[
      applied_rule_id
      applied_rule_name
      applied_rule_description
      matched_via
      days_until_check_in
      computed_refund_pct
      refund_amount
      actual_refund_pct
      override_reason
    ].freeze

    # How the rule was matched (domain §3.15). `none` means no rule
    # matched; `not_applicable` means the booking never reached confirmed,
    # so no payment was taken and the policy was not evaluated.
    MATCHED_VIA = %w[default per_lodge per_type per_lodge_and_type none not_applicable].freeze

    def self.required_keys
      REQUIRED_KEYS
    end

    def self.optional_keys
      []
    end

    def self.from_h(hash)
      payload = hash || {}
      unless payload.is_a?(Hash)
        raise ShapeError, "cancellation policy snapshot must be a JSON object, got #{payload.class}"
      end

      missing = REQUIRED_KEYS.reject { |key| payload.key?(key) }
      unless missing.empty?
        raise ShapeError, "cancellation policy snapshot is missing required keys: #{missing.join(', ')}"
      end

      unknown = payload.keys - REQUIRED_KEYS
      unless unknown.empty?
        raise ShapeError, "cancellation policy snapshot has unknown keys: #{unknown.sort.join(', ')}"
      end

      new(payload)
    end

    def applied_rule_id
      raw["applied_rule_id"]
    end

    def applied_rule_name
      raw["applied_rule_name"]
    end

    def applied_rule_description
      raw["applied_rule_description"]
    end

    def matched_via
      raw["matched_via"]
    end

    def days_until_check_in
      raw["days_until_check_in"]
    end

    def computed_refund_pct
      raw["computed_refund_pct"]
    end

    # The currency amount the booker was told they would receive.
    def refund_amount
      amount("refund_amount")
    end

    def actual_refund_pct
      raw["actual_refund_pct"]
    end

    def override_reason
      raw["override_reason"]
    end

    # True when the admin's decision differed from the matched rule.
    def overridden?
      computed_refund_pct != actual_refund_pct
    end
  end
end
