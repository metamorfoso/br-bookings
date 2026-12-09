# The shape of `Booking.discount_snapshot` as specified in domain §6.1,
# version 2.
#
# Version 1 recorded a single tier. A booking can now claim a tier per
# group of beds, so the snapshot records one row per claim. Each row keeps
# the tier's display text, because a permanent record must read the same
# even if the rule is later reworded or retired.
#
# Records written under version 1 keep parsing against `DiscountSnapshotV1`.
module Snapshots
  class DiscountSnapshotV2 < Snapshot
    REQUIRED_KEYS = %w[
      computed_at
      claims
    ].freeze

    CLAIM_KEYS = %w[
      credits
      beds
      tier_code
      tier_display_name
      tier_description
      percentage
      rule_id
      rule_was_default
      discount_amount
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

      unless payload["claims"].is_a?(Array)
        raise ShapeError, "discount snapshot claims must be an array"
      end

      reader = new(payload)
      reader.claim_breakdown
      reader
    end

    def computed_at
      raw["computed_at"]
    end

    def claims
      raw["claims"] || []
    end

    # Version 1 stored one tier on the snapshot, so `tier_display_name` was a
    # single string. Version 2 keeps one name per claim, so this reader
    # rebuilds the version 1 answer: the shared name, the distinct names joined
    # for a mixed party, or nil when nothing was claimed. Callers stay unaware
    # of the version they hold.
    def tier_display_names
      claim_breakdown.filter_map { |claim| claim["tier_display_name"] }.uniq
    end

    def tier_display_name
      names = tier_display_names
      names.empty? ? nil : names.join(", ")
    end

    # Each claim row, checked against the shape written by the builder.
    def claim_breakdown
      claims.map do |claim|
        unless claim.is_a?(Hash)
          raise ShapeError, "discount snapshot claims must be JSON objects"
        end

        missing = CLAIM_KEYS.reject { |key| claim.key?(key) }
        unless missing.empty?
          raise ShapeError, "discount snapshot claim is missing required keys: #{missing.join(', ')}"
        end

        claim
      end
    end
  end
end
