module Pricing
  # Selects and applies `PricingOverride` rows (domain §3.8).
  #
  # The SQL narrows by active flag, date overlap and scope; the two jsonb
  # filters (price basis, member tier) are applied in Ruby after loading,
  # and the precedence ordering is a model scope. The candidate set is
  # tiny, and doing the array filters in Ruby avoids Postgres jsonb
  # operator portability questions (decision recorded in
  # architecture/06-pricing-services-plan.md §5.6).
  #
  # Matching overrides **stack** in precedence order rather than one
  # winning (decision D1): priority DESC, then lodge scope over
  # accommodation-type scope, then most recently created.
  class OverrideResolver
    # @param booking [Booking]
    # @param tier [Pricing::DiscountResolver::Tier]
    def initialize(booking, tier:)
      @booking = booking
      @tier = tier
    end

    attr_reader :booking, :tier

    # The overrides whose scope, dates, basis and tier can match this
    # booking, in precedence order. Whether one applies to a particular
    # night is a separate question (`applies_on?`).
    #
    # @return [Array<PricingOverride>]
    def candidates
      @candidates ||= scoped_candidates.by_precedence.to_a.select { |override| eligible?(override) }
    end

    # Whether an override's date range covers a night. Both bounds are
    # inclusive (domain §3.8).
    def applies_on?(override, date)
      override.date_from <= date && date <= override.date_to
    end

    # Applies one override to a running price.
    #
    # @param override [PricingOverride]
    # @param running [BigDecimal]
    # @return [Array(BigDecimal, BigDecimal)] the discount (signed) and the
    #   new running price
    def apply(override, running)
      case override.effect_type
      when "percentage_off"
        discount = Amounts.round(running * Amounts.decimal(override.effect_value) / 100)
        [ discount, running - discount ]
      when "fixed_price"
        price = Amounts.round(override.effect_value)
        [ running - price, price ]
      when "free"
        [ running, BigDecimal("0") ]
      else
        raise PricingServiceError, "Unknown pricing override effect type #{override.effect_type.inspect}"
      end
    end

    private

    def scoped_candidates
      relation = PricingOverride
                 .where(active: true)
                 .where("date_from <= ?", booking.end_date)
                 .where("date_to >= ?", booking.start_date)

      if booking.accommodation_type_id.present?
        relation.where(
          "(scope_kind = 'lodge' AND scope_id = :lodge_id) OR " \
          "(scope_kind = 'accommodation_type' AND scope_id = :type_id)",
          lodge_id: booking.lodge_id,
          type_id: booking.accommodation_type_id
        )
      else
        relation.for_scope("lodge", booking.lodge_id)
      end
    end

    def eligible?(override)
      basis_filter = override.applies_to_price_bases
      if !basis_filter.nil? && !Array(basis_filter).include?(booking.price_basis)
        return false
      end

      tier_filter = override.applies_to_member_tiers
      return true if tier_filter.nil?

      # A guest — and a member with zero credits — has no tier code, so a
      # tier-restricted override never matches them (domain §3.8, D2).
      return false if tier_code.nil?

      Array(tier_filter).include?(tier_code)
    end

    def tier_code
      return nil if tier.code == "non_member"

      tier.code
    end
  end
end
