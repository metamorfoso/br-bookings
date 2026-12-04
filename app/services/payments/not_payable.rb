module Payments
  # Raised when the booking is not in a state that can be paid (§7).
  class NotPayable < ServiceError
    attr_reader :booking

    def initialize(booking: nil)
      @booking = booking
      super("This booking cannot be paid. It is not awaiting payment.")
    end
  end
end
