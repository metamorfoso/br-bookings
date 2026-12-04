module Payments
  # Base class for payment-domain refusals (§7).
  #
  # These are business outcomes the member can act on, not programming
  # errors: the hold lapsed, the booking is in the wrong state, or the
  # amount is not chargeable. The controller renders the message.
  class ServiceError < StandardError
  end
end
