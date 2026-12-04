module Payments
  # Raised when a second succeeded charge would be written (§8, §13). The
  # partial unique index is the database-level backstop.
  class AlreadyCharged < ServiceError
    attr_reader :booking

    def initialize(booking: nil)
      @booking = booking
      super("This booking has already been paid.")
    end
  end
end
