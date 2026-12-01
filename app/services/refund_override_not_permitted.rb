# Raised when self-service supplies an override, or when a booking that
# never reached `confirmed` (and so took no payment) is overridden.
class RefundOverrideNotPermitted < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("Only an admin may override the refund, and a booking with no payment cannot be refunded.")
  end
end
