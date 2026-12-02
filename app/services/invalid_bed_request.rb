# Raised when a booking's bed request cannot be understood (domain §3.9a,
# §11.21).
#
# The request names a kind and a positive integer count. Anything else — an
# unknown kind, a zero or negative count, a float, or a decimal string — is
# a form defect the caller must fix rather than a request the system can
# quietly reinterpret.
class InvalidBedRequest < BookingServiceError
  attr_reader :bed_kind, :count

  # @param bed_kind [String, nil] the requested kind, if one was given
  # @param count [Object] the offending count as supplied
  def initialize(bed_kind: nil, count: nil)
    @bed_kind = bed_kind
    @count = count

    super("The bed request #{bed_kind ? "#{bed_kind.inspect} " : ''}with count #{count.inspect} is not valid.")
  end
end
