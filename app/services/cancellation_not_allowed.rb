# Raised when a booking is not in a cancellable state (domain §4.7,
# decision D3 in architecture/07-cancellation-services-plan.md).
class CancellationNotAllowed < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    status = booking&.status || "unknown"
    super("This booking cannot be cancelled from #{status.to_s.humanize.downcase}.")
  end
end
