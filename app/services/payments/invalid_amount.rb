module Payments
  # Raised when the frozen total is not positive and therefore cannot be
  # charged (§7).
  class InvalidAmount < ServiceError
    attr_reader :booking

    def initialize(booking: nil)
      @booking = booking
      super("This booking has no amount to pay.")
    end
  end
end
