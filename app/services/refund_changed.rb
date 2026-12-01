# Raised when the refund has changed since the preview the booker saw
# (domain §4.7 step 3). The UI must re-display the new figure and ask for
# confirmation again; no writes happen.
class RefundChanged < CancellationServiceError
  attr_reader :expected, :actual

  def initialize(expected: nil, actual: nil)
    @expected = expected
    @actual = actual
    super("The refund amount changed from #{Pricing::Amounts.format(expected)} " \
          "to #{Pricing::Amounts.format(actual)}. Review the new amount before confirming.")
  end
end
