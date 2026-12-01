# Raised when a booking that already carries a `pricing_snapshot` is
# priced again (domain §6.2, §11.18.5).
#
# The snapshot is a frozen record written once at submit. Re-pricing an
# existing booking is an unresolved policy question; until it is decided,
# a second price is an error rather than silent drift.
class AlreadyPriced < PricingServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("This booking has already been priced.")
  end
end
