module Pricing
  # The three-layer pricing loop (domain §3.7, §3.8, §3.14, §6.2).
  #
  # Pure: it reads models and returns a `Result`, writing nothing. The
  # persistence, audit and line-item rules live in `BookingPricer`, so the
  # arithmetic can be tested without touching the database.
  #
  # Layers, in order:
  #
  #   1. base        — PricingTable cell, multiplied by beds on the bed basis
  #   2. member      — each credit group's MemberDiscount percentage off its
  #                    share of the base
  #   3. overrides   — every matching PricingOverride, in precedence order
  #
  # A booking with several credit groups (a family with different
  # work-party days) splits the base by bed share, so each group is
  # discounted at its own tier. A booking with no claims has one
  # zero-percent group and prices exactly as before.
  #
  # The check-in date selects the table and the tiers for the whole stay
  # (decision D3); overrides are applied per night by their own dates.
  class Calculator
    # @param booking [Booking]
    # @param beds [Array<Bed>, nil] allocated beds in allocation order. When
    #   omitted, the booking's assigned beds are used, so a test can price a
    #   booking with hand-written assignments.
    # @param bed_count [Integer, nil] the number of beds to price without
    #   allocated beds. Used by the read-only quote, which prices the
    #   requested mix before anything is allocated
    #   (architecture/09-public-booking-flow-plan.md §7.2).
    def initialize(booking, beds: nil, bed_count: nil, rooms: nil)
      @booking = booking
      @beds = beds
      @bed_count = bed_count
      @rooms = rooms
    end

    attr_reader :booking

    # @raise [BookingServiceError] when the booking cannot be priced
    # @return [Pricing::Result]
    def call
      policy = TargetResolver.new(booking).permitted_policy!
      table = TableResolver.new(booking, policy: policy).call
      groups = ClaimsResolver.new(booking, bed_count: bed_count).call
      guard_claim_coverage!(groups)
      resolver = OverrideResolver.new(booking, groups: groups)
      overrides = resolver.candidates

      nights = booking.night_dates.map do |date|
        build_night(date, table: table, groups: groups, resolver: resolver, overrides: overrides)
      end

      Result.new(
        booking: booking,
        beds: beds,
        rooms: @rooms || [],
        policy: policy,
        table: table,
        credit_groups: groups,
        nights: nights,
        overrides: overrides
      )
    end

    private

    def beds
      @beds ||= booking.beds.distinct.order(:capacity, :id).to_a
    end

    # The bed basis. A quote passes the requested count because nothing has
    # been allocated yet; the submit path passes the allocated beds.
    def bed_count
      return 1 if booking.product&.room?

      @bed_count.nil? ? beds.size : @bed_count
    end

    def build_night(date, table:, groups:, resolver:, overrides:)
      night_type = date.saturday? ? "saturday" : "weekday"
      base = base_price(table, night_type)
      credit_discounts = credit_discounts(base, groups)
      member_discount = Amounts.sum(credit_discounts)
      running = base - member_discount

      applied = {}
      overrides.each do |override|
        next unless resolver.applies_on?(override, date)

        discount, running = resolver.apply(override, running)
        applied[override.id] = discount
      end

      Night.new(
        date: date,
        night_type: night_type,
        beds: bed_count,
        base_price: base,
        price_basis: booking.price_basis,
        member_discount_pct: effective_percentage(base, member_discount),
        member_discount_amount: member_discount,
        credit_discounts: credit_discounts,
        override_discount_amount: Amounts.sum(applied.values),
        final_price: running,
        override_discounts: applied
      )
    end

    # Every bed being priced must appear in exactly one claim group. Without
    # this, a dropped claim silently discounts only part of the base while
    # still producing a plausible total.
    def guard_claim_coverage!(groups)
      return unless %w[bed room].include?(booking.price_basis)

      covered = groups.sum { |group| group.beds.to_i }
      return if covered == bed_count

      unit = booking.price_basis == "room" ? "room" : "bed"
      raise PricingServiceError,
            "Claim coverage #{covered} does not match the #{bed_count} #{unit}(s) being priced."
    end

    def base_price(table, night_type)
      rate = table.rate_for(booking.price_basis, night_type)

      if rate.nil?
        raise PricingCellMissing.new(table: table, price_basis: booking.price_basis, night_type: night_type)
      end

      rate = Amounts.round(rate)

      booking.price_basis == "bed" ? rate * bed_count : rate
    end

    # One rounded discount per credit group, in group order. Rounding each
    # group separately keeps the per-claim lines in the summary summing to
    # the total discount.
    def credit_discounts(base, groups)
      total_beds = Amounts.decimal(groups.sum(&:beds))

      groups.map do |group|
        share = Amounts.decimal(group.beds) / total_beds
        Amounts.round(base * share * Amounts.decimal(group.percentage) / 100)
      end
    end

    # The blended percentage the snapshot records for the night, so a
    # mixed party still has one number to show. Two decimals is display
    # precision; the money above is computed per group.
    def effective_percentage(base, member_discount)
      return BigDecimal("0") if Amounts.decimal(base).zero?

      (Amounts.decimal(member_discount) / Amounts.decimal(base) * 100).round(2)
    end
  end
end
