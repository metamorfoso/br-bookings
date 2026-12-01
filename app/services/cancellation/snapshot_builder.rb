module Cancellation
  # Builds `BookingCancellation.policy_snapshot` exactly as domain §6.3
  # specifies.
  #
  # The payload is validated by round-tripping it through the versioned
  # reader before anything is saved. A missing or extra key fails here,
  # not years later at read time.
  class SnapshotBuilder
    attr_reader :refund

    # @param refund [Cancellation::Refund]
    def initialize(refund)
      @refund = refund
    end

    # @return [Hash] the §6.3 payload
    # @raise [Snapshots::Snapshot::ShapeError] when the shape is wrong
    def call
      payload = {
        "applied_rule_id" => refund.rule&.id,
        "applied_rule_name" => rule_name,
        "applied_rule_description" => rule_description,
        "matched_via" => refund.matched_via,
        "days_until_check_in" => refund.days_until_check_in,
        "computed_refund_pct" => refund.computed_refund_pct.to_f,
        "refund_amount" => Pricing::Amounts.format(refund.actual_refund_amount),
        "actual_refund_pct" => refund.actual_refund_pct.to_f,
        "override_reason" => refund.override_reason
      }

      Snapshots::CancellationPolicySnapshot.from_h(payload, version: 1)
      payload
    end

    private

    def rule_name
      return refund.rule.name unless refund.rule.nil?

      refund.booking.confirmed? ? "No rule matched" : "No payment taken"
    end

    def rule_description
      return refund.rule.description.presence || refund.rule.name unless refund.rule.nil?

      refund.explanation
    end
  end
end
