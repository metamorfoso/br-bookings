# Raised when the lodge's policy does not permit the requested booking
# (domain §3.6a, §4.6).
#
# The `Policy` decides what is *offered*; availability decides what is
# *free*. This error is about the first of those: the lodge does not sell
# that product at all, so no amount of availability would help.
class LodgeNotBookable < BookingServiceError
  attr_reader :lodge, :booking_kind

  # @param lodge [Lodge] the lodge the booking was requested at
  # @param booking_kind [String] the kind of booking that was refused
  # @param reason [String] a member-facing explanation
  def initialize(lodge:, booking_kind:, reason: nil)
    @lodge = lodge
    @booking_kind = booking_kind

    super(
      reason ||
        "#{lodge.name} does not offer #{booking_kind == 'lodge' ? 'whole-lodge' : 'bed'} bookings."
    )
  end
end
