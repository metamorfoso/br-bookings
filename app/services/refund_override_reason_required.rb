# Raised when an admin overrides the refund percentage without recording
# why. The snapshot keeps both figures; the reason is what makes the
# difference explainable later.
class RefundOverrideReasonRequired < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("An override reason is required when the refund differs from the policy.")
  end
end
