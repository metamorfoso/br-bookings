# Raised when the requested booking names no beds at all (domain §11.21).
#
# A request must say *which* beds. There is no "any" kind in v1: the
# member names the kinds and the counts, and the system fulfils exactly
# that or explains why it cannot (domain §11.16).
class EmptyBedRequest < BookingServiceError
  def initialize
    super("A booking must request at least one bed, naming the kind and the count.")
  end
end
