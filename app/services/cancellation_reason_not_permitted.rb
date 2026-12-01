# Raised when the reason is missing, unknown, or not offered to the
# self-service flow (decision D11 in
# architecture/07-cancellation-services-plan.md).
class CancellationReasonNotPermitted < CancellationServiceError
  attr_reader :booking, :reason

  def initialize(booking: nil, reason: nil)
    @booking = booking
    @reason = reason
    super("That cancellation reason is not available for this cancellation.")
  end
end
