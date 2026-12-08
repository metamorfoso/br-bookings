module Admin
  # A business refusal from an admin action. The controller shows the
  # message and leaves the booking untouched.
  class BookingStateError < StandardError
  end
end
