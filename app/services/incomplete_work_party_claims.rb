# Raised when a member splits work-party codes across the beds but the
# submitted form does not carry a code slot for every bed, which means the
# page and the request disagree (a stale form, or tampering).
#
# A blank code is a real choice and is not this error: it means "no credits
# for this bed". Only a missing slot is refused.
class IncompleteWorkPartyClaims < BookingServiceError
  def initialize
    super("Choose a work-party code for every bed, or use one code for all of them.")
  end
end
