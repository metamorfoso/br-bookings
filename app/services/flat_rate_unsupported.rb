# Raised when a booking carries an admin flat-rate override (decision D4
# in architecture/06-pricing-services-plan.md).
#
# The domain does not yet say what `nights[]` should contain when a flat
# rate applies, nor whether discounts apply on top. Until the admin slice
# settles that, pricing defers rather than writing a half-specified
# snapshot.
class FlatRateUnsupported < PricingServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("Flat-rate bookings cannot be priced by the automatic pricing engine yet.")
  end
end
