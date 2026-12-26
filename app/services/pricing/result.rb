module Pricing
  # The calculator's output (domain §6.1, §6.2). A value object: it holds
  # everything the writer needs, and the snapshot and line-item shapes are
  # derived from it on demand.
  #
  # The calculator writes nothing. `BookingPricer` is the only class that
  # persists a `Result`.
  class Result
    # @param booking [Booking]
    # @param beds [Array<Bed>] allocated beds, in allocation order
    # @param policy [Policy] the policy in force
    # @param table [PricingTable] the selected rate card
    # @param credit_groups [Array<Pricing::ClaimsResolver::Group>] the
    #   resolved work-party claims, one discount applied per group per night
    # @param nights [Array<Pricing::Night>]
    # @param overrides [Array<PricingOverride>] candidates in precedence order
    def initialize(booking:, beds:, policy:, table:, credit_groups:, nights:, overrides:, rooms: [])
      @booking = booking
      @beds = beds
      @rooms = rooms
      @policy = policy
      @table = table
      @credit_groups = credit_groups
      @nights = nights
      @overrides = overrides
    end

    attr_reader :booking, :beds, :rooms, :policy, :table, :credit_groups, :nights, :overrides

    # The pre-discount price: the sum of the per-night base prices.
    def base_price
      Amounts.sum(nights.map(&:base_price))
    end

    def member_discount_amount
      Amounts.sum(nights.map(&:member_discount_amount))
    end

    def override_discount_amount
      Amounts.sum(nights.map(&:override_discount_amount))
    end

    # The member discount per credit group, summed across nights and
    # aligned with `credit_groups`. This is what the booking summary shows
    # one line per, so a mixed party explains its own price.
    #
    # @return [Array<BigDecimal>]
    def member_discounts_by_group
      @member_discounts_by_group ||= credit_groups.each_index.map do |index|
        Amounts.sum(nights.map { |night| night.credit_discounts[index] })
      end
    end

    # Everything taken off `base_price` to reach `total`.
    def discount_amount
      member_discount_amount + override_discount_amount
    end

    # The sums of the rounded per-night amounts, so the totals and the line
    # items reconcile exactly (decision D8).
    def total
      Amounts.sum(nights.map(&:final_price))
    end

    # The overrides that applied to at least one night, each with the sum
    # of its per-night discounts. Signed: a `fixed_price` above the running
    # price records a negative discount (a surcharge-like adjustment).
    #
    # @return [Array<Array(PricingOverride, BigDecimal)>]
    def applied_overrides
      @applied_overrides ||= overrides.filter_map do |override|
        applied = nights.select { |night| night.override_discounts.key?(override.id) }
        next if applied.empty?

        [ override, Amounts.sum(applied.map { |night| night.override_discounts[override.id] }) ]
      end
    end

    # The §6.2 payload, validated against the versioned reader.
    def snapshot
      @snapshot ||= SnapshotBuilder.new(self).call
    end

    # The §6.1 payload, validated against the versioned reader.
    def discount_snapshot
      @discount_snapshot ||= SnapshotBuilder.new(self).discount_snapshot
    end

    # `LineItem` attributes, one per night, derived from the snapshot.
    def line_items
      @line_items ||= LineItemBuilder.new(self).call
    end
  end
end
