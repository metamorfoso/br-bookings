# Raised when a `confirmed` booking has no succeeded charge.
#
# Payment rows are created at confirmation (domain §3.17), so this is a
# data-integrity fault, not a policy outcome. Refusing loudly is better
# than recording a 0% cancellation for a booking whose history says money
# moved.
class NoChargeToRefund < CancellationServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("This booking has no successful charge to refund.")
  end
end
