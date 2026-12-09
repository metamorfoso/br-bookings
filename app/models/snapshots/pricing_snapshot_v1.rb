# The shape of `Booking.pricing_snapshot` as specified in domain §6.2.
#
# This class holds the readers; `PricingSnapshot` dispatches to it by
# version. A future shape change means: add `PricingSnapshotV2` with its own
# reader, bump the version column, and register it. Records written under
# version 1 keep parsing against this class.
module Snapshots
  class PricingSnapshotV1 < Snapshot
    REQUIRED_KEYS = %w[
      computed_at
      target
      price_basis
      beds_occupied
      bed_capacities
      accommodation_type
      flat_rate_override_applied
      base_pricing
      member_discount
      overrides_applied
      nights
      subtotal
      member_discount_total
      override_discount_total
      total
      currency
      flat_rate_override_amount
    ].freeze

    # The per-night breakdown keys (domain §6.2).
    NIGHT_KEYS = %w[
      date
      night_type
      beds
      base_price
      base_price_basis
      member_discount_pct
      member_discount_amount
      override_discount_amount
      final_price
    ].freeze

    # The per-night `base_price_basis` values (domain §6.2).
    BASE_PRICE_BASES = %w[bed_rate lodge_rate flat_rate].freeze

    def self.required_keys
      REQUIRED_KEYS
    end

    def self.optional_keys
      []
    end

    def self.from_h(hash)
      payload = hash || {}
      unless payload.is_a?(Hash)
        raise ShapeError, "pricing snapshot must be a JSON object, got #{payload.class}"
      end

      missing = REQUIRED_KEYS.reject { |key| payload.key?(key) }
      unless missing.empty?
        raise ShapeError, "pricing snapshot is missing required keys: #{missing.join(', ')}"
      end

      unknown = payload.keys - REQUIRED_KEYS - optional_keys
      unless unknown.empty?
        raise ShapeError, "pricing snapshot has unknown keys: #{unknown.sort.join(', ')}"
      end

      new(payload)
    end

    def computed_at
      raw["computed_at"]
    end

    def target
      raw["target"]
    end

    def target_kind
      target.is_a?(Hash) ? target["kind"] : nil
    end

    def target_id
      target.is_a?(Hash) ? target["id"] : nil
    end

    def price_basis
      raw["price_basis"]
    end

    def beds_occupied
      raw["beds_occupied"]
    end

    def bed_capacities
      raw["bed_capacities"]
    end

    def accommodation_type
      raw["accommodation_type"]
    end

    def flat_rate_override_applied
      raw["flat_rate_override_applied"]
    end

    def base_pricing
      raw["base_pricing"]
    end

    def member_discount
      raw["member_discount"]
    end

    # The tier names inside `member_discount`. Version 1 keeps a single tier
    # there; version 2 overrides this to read its per-claim rows, so callers
    # do not need to know which shape they hold.
    def member_discount_tier_display_names
      [ member_discount&.dig("tier_display_name") ].compact
    end

    def overrides_applied
      raw["overrides_applied"] || []
    end

    def nights
      raw["nights"] || []
    end

    def subtotal
      amount_or_zero("subtotal")
    end

    def member_discount_total
      amount_or_zero("member_discount_total")
    end

    def override_discount_total
      amount_or_zero("override_discount_total")
    end

    def total
      amount_or_zero("total")
    end

    def currency
      raw["currency"]
    end

    def flat_rate_override_amount
      amount("flat_rate_override_amount")
    end

    # The nights, checked against the per-night shape.
    def night_breakdown
      nights.map do |night|
        unless night.is_a?(Hash)
          raise ShapeError, "pricing snapshot night entries must be JSON objects"
        end

        missing = NIGHT_KEYS.reject { |key| night.key?(key) }
        unless missing.empty?
          raise ShapeError, "pricing snapshot night entry is missing required keys: #{missing.join(', ')}"
        end

        night
      end
    end
  end
end
