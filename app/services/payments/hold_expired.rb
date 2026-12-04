module Payments
  # Raised when the bed hold has lapsed but the sweep has not yet
  # abandoned the booking (§7, §13). No money moves.
  class HoldExpired < ServiceError
    attr_reader :booking

    def initialize(booking: nil)
      @booking = booking
      super("This hold has expired. Please start a new booking.")
    end
  end
end
