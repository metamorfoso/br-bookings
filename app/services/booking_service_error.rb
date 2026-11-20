# Base class for the domain errors the service layer raises.
#
# These are *business* failures, not programming errors: a request that
# cannot be satisfied because the beds are taken is a normal outcome the
# caller is expected to explain to a member (domain §4.5, §4.6).
#
# The distinction matters. A refusal raises one of these, carrying enough
# detail for the caller to say what went wrong in terms the member can act
# on. An unexpected database error is not wrapped — it surfaces as itself,
# because it means something is wrong with the system rather than with the
# request.
class BookingServiceError < StandardError
end
