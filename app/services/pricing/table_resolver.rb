module Pricing
  # Selects the `PricingTable` that prices a booking (domain §3.6a, §3.7).
  #
  # The policy pin wins outright. Otherwise the most specific active table
  # for the lodge (or its accommodation type) is walked in specificity
  # order until one has a rate for the booking's price basis. A table with
  # no usable basis falls through; a table with a basis but a missing night
  # type does not — the night loop raises `PricingCellMissing` when it asks
  # for that rate (domain §3.7).
  #
  # The check-in date decides validity for the whole stay (decision D3).
  class TableResolver
    # @param booking [Booking]
    # @param policy [Policy] the policy in force
    def initialize(booking, policy:)
      @booking = booking
      @policy = policy
    end

    attr_reader :booking, :policy

    # @raise [PricingTableNotFound] when no table can price the booking
    # @raise [PricingCellMissing] when the policy pins a table without the basis
    # @return [PricingTable]
    def call
      policy.pricing_table_id.present? ? pinned_table : scoped_table
    end

    private

    # A pinned table is authoritative: the specificity ordering does not
    # apply, and an inactive or out-of-date pin is still used (domain
    # §3.6a). A pin that no longer exists is a configuration error.
    def pinned_table
      table = PricingTable.find_by(id: policy.pricing_table_id)

      if table.nil?
        raise PricingTableNotFound.new(
          lodge: booking.lodge,
          date: booking.start_date,
          reason: "The price list configured for #{booking.lodge.name} no longer exists."
        )
      end

      ensure_priceable!(table)

      table
    end

    def scoped_table
      table = candidates.find { |candidate| candidate.priceable?(booking.price_basis) }

      if table.nil?
        raise PricingTableNotFound.new(lodge: booking.lodge, date: booking.start_date)
      end

      table
    end

    def candidates
      PricingTable
        .active_on(booking.start_date)
        .for_scopes(
          lodge_id: booking.lodge_id,
          accommodation_type_id: booking.accommodation_type_id
        )
        .by_specificity
        .to_a
    end

    def ensure_priceable!(table)
      return if table.priceable?(booking.price_basis)

      raise PricingCellMissing.new(table: table, price_basis: booking.price_basis)
    end
  end
end
