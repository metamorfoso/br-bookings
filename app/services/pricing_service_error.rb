# Base class for the pricing engine's domain errors (domain §3.7, §3.8,
# §3.14, §6.2).
#
# These are *business* failures, not programming errors: a booking that
# cannot be priced because no rate card covers its dates is a normal
# outcome the caller is expected to explain to a member. They inherit
# `BookingServiceError` so the booking form can catch the whole family.
class PricingServiceError < BookingServiceError
end
