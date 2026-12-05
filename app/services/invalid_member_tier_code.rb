# Raised when a member claims a work-party code the tier table does not
# offer: unknown, inactive, outside its validity dates, or tampered with.
# The tier codes are the only work-party values a member may claim.
class InvalidMemberTierCode < BookingServiceError
  attr_reader :code

  def initialize(code:)
    @code = code

    super("That work party code is not recognised.")
  end
end
