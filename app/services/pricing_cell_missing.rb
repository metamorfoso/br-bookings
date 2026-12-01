# Raised when the selected `PricingTable` has no rate for the booking's
# basis and night type (domain §3.7).
#
# The table resolver falls through candidates at the *basis* level only. A
# table that has a `bed` section but no `saturday` rate is selected, and
# the night loop then raises this rather than pricing the night at zero.
class PricingCellMissing < PricingServiceError
  attr_reader :table, :price_basis, :night_type

  # @param table [PricingTable, nil] the table that was selected
  # @param price_basis [String] "bed" or "lodge"
  # @param night_type [String, nil] "weekday" / "saturday", or nil when the
  #   whole basis is absent
  # @param reason [String, nil]
  def initialize(table: nil, price_basis: nil, night_type: nil, reason: nil)
    @table = table
    @price_basis = price_basis
    @night_type = night_type

    super(
      reason ||
        if table && night_type
          "The price list #{table.name.inspect} has no #{price_basis} rate for #{night_type} nights."
        elsif table
          "The price list #{table.name.inspect} has no #{price_basis} rates."
        else
          "This booking has no rate for those nights."
        end
    )
  end
end
