# Raised when the price under the lodge lock no longer matches the figure
# the member confirmed (architecture/09-public-booking-flow-plan.md D6).
#
# The hidden `quoted_total` is a UX guard, not a security boundary: the
# server always computes the authoritative total. A mismatch unwinds the
# submit transaction, so the assignments, snapshot, line items, and pricing
# event all roll back; the caller discards the clean draft and streams the
# new quote for the member to confirm again.
class PriceChanged < BookingServiceError
  attr_reader :expected, :actual

  def initialize(expected: nil, actual: nil)
    @expected = expected
    @actual = actual
    super("The price changed from #{Pricing::Amounts.format(expected)} " \
          "to #{Pricing::Amounts.format(actual)}. Review the new total before confirming.")
  end
end
