module Payments
  # Raised when an admin records a manual payment for an amount that does
  # not equal the booking total. Partial payments are not modelled.
  class AmountMismatch < ServiceError
    attr_reader :booking, :amount

    def initialize(booking: nil, amount: nil)
      @booking = booking
      @amount = amount
      super("The amount must equal the booking total.")
    end
  end
end
