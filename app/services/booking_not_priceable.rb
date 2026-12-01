# Raised when pricing is attempted for a booking that is not a draft
# (domain §4, §6.2).
#
# Pricing is part of submission, and the snapshot is frozen at that point.
# A booking that has already left draft has no business being priced.
class BookingNotPriceable < PricingServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    status = booking&.status || "unknown"
    super("Only a draft booking can be priced; this one is #{status.humanize.downcase}.")
  end
end
