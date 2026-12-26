module Pricing
  # Builds the frozen `Booking.pricing_snapshot` payload (domain §6.2) and
  # its companion `discount_snapshot` (domain §6.1).
  #
  # The payload is validated by round-tripping it through the versioned
  # reader before it is returned, so a shape drift fails at write time
  # rather than years later at read time (stack §4.5).
  #
  # Version 2 records one discount row per work-party credit group, so a
  # booking made for a family explains each group's tier and amount.
  class SnapshotBuilder
    SNAPSHOT_VERSION = 2

    # @param result [Pricing::Result]
    def initialize(result)
      @result = result
    end

    attr_reader :result

    # The §6.2 payload, exactly `PricingSnapshotV2::REQUIRED_KEYS`.
    #
    # `target.id` is the **lodge id** (decision D6): under the roomless
    # model there is no target row, and the lodge is the only stable entity
    # id in the target. `target.bed_ids` is the allocated bed list in
    # allocation order — every active bed for a whole-lodge booking.
    #
    # @return [Hash]
    def call
      payload = {
        "computed_at" => computed_at,
        "target" => target,
        "price_basis" => booking.price_basis,
        "beds_occupied" => result.beds.size,
        "bed_capacities" => result.beds.map(&:capacity),
        "accommodation_type" => booking.accommodation_type&.code,
        "flat_rate_override_applied" => false,
        "base_pricing" => base_pricing,
        "member_discount" => member_discount,
        "overrides_applied" => overrides_applied,
        "nights" => result.nights.map(&:to_h),
        "subtotal" => Amounts.format(result.base_price),
        "member_discount_total" => Amounts.format(result.member_discount_amount),
        "override_discount_total" => Amounts.format(result.override_discount_amount),
        "total" => Amounts.format(result.total),
        "currency" => booking.currency,
        "flat_rate_override_amount" => nil
      }

      # Validate both the top-level shape and the per-night entries.
      Snapshots::PricingSnapshot.from_h(payload, version: SNAPSHOT_VERSION).night_breakdown

      payload
    end

    # The §6.1 payload, exactly `DiscountSnapshotV2::REQUIRED_KEYS`.
    #
    # @return [Hash]
    def discount_snapshot
      payload = {
        "computed_at" => computed_at,
        "claims" => credit_claims
      }

      Snapshots::DiscountSnapshot.from_h(payload, version: SNAPSHOT_VERSION)

      payload
    end

    private

    def booking = result.booking

    def computed_at
      Time.current.utc.iso8601
    end

    def target
      payload = {
        "kind" => booking.booking_kind,
        "id" => booking.lodge_id,
        "label" => target_label,
        "lodge_id" => booking.lodge_id,
        "bed_ids" => result.beds.map(&:id)
      }
      if booking.product&.room?
        payload["room_id"] = booking.room_id
        payload["room_name"] = booking.room&.name
      elsif booking.product&.whole_lodge?
        payload["room_ids"] = result.rooms.map(&:id)
      end
      payload
    end

    def target_label
      case booking.product&.request_shape
      when :single_room
        "#{booking.room.name} at #{booking.lodge.name}"
      when :whole_inventory
        "Whole lodge at #{booking.lodge.name}"
      else
        "#{result.beds.size} #{result.beds.size == 1 ? 'bed' : 'beds'} at #{booking.lodge.name}"
      end
    end

    def base_pricing
      {
        "table_id" => result.table.id,
        "table_name" => result.table.name,
        "scope_kind" => result.table.scope_kind,
        "matched_cell" => matched_cell,
        "policy_id" => result.policy.id,
        "policy_pricing_table_id" => result.policy.pricing_table_id
      }
    end

    # §6.2 shows a single `basis.night_type` cell. A stay can span both
    # night types, so the exact cell is used only when every night shares a
    # type; otherwise `basis.*` records that the stay used both. The reader
    # does not validate this field.
    def matched_cell
      types = result.nights.map(&:night_type).uniq
      types.size == 1 ? "#{booking.price_basis}.#{types.first}" : "#{booking.price_basis}.*"
    end

    # The booking-level view of the member discount. A mixed party has one
    # row per group, and `effective_percentage` is the blended rate the
    # totals imply.
    def member_discount
      {
        "effective_percentage" => effective_percentage.to_f,
        "claims" => credit_claims
      }
    end

    # One row per credit group, with its tier and the money it saved. A
    # booking with no claims carries the single non-member group, so the
    # array still explains the zero discount.
    def credit_claims
      discounts = result.member_discounts_by_group

      result.credit_groups.each_with_index.map do |group, index|
        {
          "credits" => group.credits,
          "beds" => group.beds,
          "tier_code" => group.code,
          "tier_display_name" => group.display_name,
          "tier_description" => group.description,
          "percentage" => group.percentage.to_f,
          "rule_id" => group.rule_id,
          "rule_was_default" => group.rule_was_default,
          "discount_amount" => Amounts.format(discounts[index])
        }
      end
    end

    def effective_percentage
      base = result.base_price
      return BigDecimal("0") if Amounts.decimal(base).zero?

      (Amounts.decimal(result.member_discount_amount) / Amounts.decimal(base) * 100).round(2)
    end

    def overrides_applied
      result.applied_overrides.map do |override, discount|
        {
          "override_id" => override.id,
          "name" => override.name,
          "description" => override.description,
          "effect_type" => override.effect_type,
          "effect_value" => override.effect_value&.to_f,
          "computed_discount" => Amounts.format(discount)
        }
      end
    end
  end
end
