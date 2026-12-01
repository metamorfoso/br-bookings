# Raised when the stay has already started (domain §4.7): cancellation is
# permitted up to and including the check-in day.
class CancellationDeadlinePassed < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("Cancellation is closed because the stay has already started.")
  end
end
