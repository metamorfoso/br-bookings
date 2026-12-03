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
  #   2. member      — MemberDiscount percentage off the base
  #   3. overrides   — every matching PricingOverride, in precedence order
  #
  # The check-in date selects the table and the tier for the whole stay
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
    def initialize(booking, beds: nil, bed_count: nil)
      @booking = booking
      @beds = beds
      @bed_count = bed_count
    end

    attr_reader :booking

    # @raise [BookingServiceError] when the booking cannot be priced
    # @return [Pricing::Result]
    def call
      policy = TargetResolver.new(booking).permitted_policy!
      table = TableResolver.new(booking, policy: policy).call
      tier = DiscountResolver.new(booking).call
      resolver = OverrideResolver.new(booking, tier: tier)
      overrides = resolver.candidates

      nights = booking.night_dates.map do |date|
        build_night(date, table: table, tier: tier, resolver: resolver, overrides: overrides)
      end

      Result.new(
        booking: booking,
        beds: beds,
        policy: policy,
        table: table,
        tier: tier,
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
      @bed_count.nil? ? beds.size : @bed_count
    end

    def build_night(date, table:, tier:, resolver:, overrides:)
      night_type = date.saturday? ? "saturday" : "weekday"
      base = base_price(table, night_type)
      member_discount = member_discount(base, tier)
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
        member_discount_pct: tier.percentage,
        member_discount_amount: member_discount,
        override_discount_amount: Amounts.sum(applied.values),
        final_price: running,
        override_discounts: applied
      )
    end

    def base_price(table, night_type)
      rate = table.rate_for(booking.price_basis, night_type)

      if rate.nil?
        raise PricingCellMissing.new(table: table, price_basis: booking.price_basis, night_type: night_type)
      end

      rate = Amounts.round(rate)

      booking.price_basis == "bed" ? rate * bed_count : rate
    end

    # Half-up to cents, per night (decision D8).
    def member_discount(base, tier)
      Amounts.round(base * Amounts.decimal(tier.percentage) / 100)
    end
  end
end
