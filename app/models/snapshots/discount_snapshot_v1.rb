# The shape of `Booking.discount_snapshot` as specified in domain §6.1.
#
# `tier_description` is stored so the booker-facing explanation remains
# accurate on old bookings even if the rule is later reworded or retired.
module Snapshots
  class DiscountSnapshotV1 < Snapshot
    REQUIRED_KEYS = %w[
      tier_code
      tier_display_name
      tier_description
      claimed_credits
      percentage
      rule_id
      rule_was_default
      computed_at
    ].freeze

    def self.required_keys
      REQUIRED_KEYS
    end

    def self.optional_keys
      []
    end

    def self.from_h(hash)
      payload = hash || {}
      unless payload.is_a?(Hash)
        raise ShapeError, "discount snapshot must be a JSON object, got #{payload.class}"
      end

      missing = REQUIRED_KEYS.reject { |key| payload.key?(key) }
      unless missing.empty?
        raise ShapeError, "discount snapshot is missing required keys: #{missing.join(', ')}"
      end

      unknown = payload.keys - REQUIRED_KEYS
      unless unknown.empty?
        raise ShapeError, "discount snapshot has unknown keys: #{unknown.sort.join(', ')}"
      end

      new(payload)
    end

    def tier_code
      raw["tier_code"]
    end

    def tier_display_name
      raw["tier_display_name"]
    end

    def tier_description
      raw["tier_description"]
    end

    def claimed_credits
      raw["claimed_credits"]
    end

    def percentage
      raw["percentage"]
    end

    def rule_id
      raw["rule_id"]
    end

    def rule_was_default
      raw["rule_was_default"]
    end

    def computed_at
      raw["computed_at"]
    end
  end
end
