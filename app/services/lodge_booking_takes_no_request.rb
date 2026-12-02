# Raised when a whole-lodge booking is given individual bed requests
# (domain §3.9a, §4.5).
#
# A whole-lodge booking means "every active bed at the lodge" — a rule, not
# a list the member composed. Silently ignoring a supplied request would
# hide a form bug, so the shape is refused.
class LodgeBookingTakesNoRequest < BookingServiceError
  attr_reader :lodge, :booking_kind

  # @param lodge [Lodge, nil] the lodge the booking was requested at
  # @param booking_kind [String] the kind of booking that was refused
  def initialize(lodge: nil, booking_kind: "lodge")
    @lodge = lodge
    @booking_kind = booking_kind

    super("A whole-lodge booking does not take individual bed requests.")
  end
end
