# Raised when a booking already has its one permanent cancellation record
# (domain §3.11). A reversed booking keeps that row, so re-cancellation
# must go through the (deferred) correction workflow.
class CancellationAlreadyExists < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("This booking has already been cancelled.")
  end
end
