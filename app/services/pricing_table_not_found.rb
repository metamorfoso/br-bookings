# Raised when no usable `PricingTable` exists for a booking (domain §3.6a,
# §3.7).
#
# This is the "no cell means not bookable" rule: a booking is never priced
# at zero because the rate card is missing or the policy points at a table
# that no longer exists.
class PricingTableNotFound < PricingServiceError
  attr_reader :lodge, :date

  # @param lodge [Lodge, nil] the lodge being priced
  # @param date [Date, nil] the check-in date the lookup used
  # @param reason [String, nil] a member-facing explanation
  def initialize(lodge: nil, date: nil, reason: nil)
    @lodge = lodge
    @date = date

    super(
      reason ||
        if lodge
          "#{lodge.name} has no price list for #{date ? "those dates" : "this booking"}."
        else
          "This booking has no price list for those dates."
        end
    )
  end
end
