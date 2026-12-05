module Payments
  # Enqueues expiry for every live attempt on a booking
  # (architecture/12-payment-confirmation-states.md §11).
  #
  # Callers run this after their booking transaction commits, so the job never
  # locks an attempt while the caller holds the booking row.
  module ExpireOpenAttempts
    class << self
      def call(booking)
        booking.checkout_attempts.live.find_each do |attempt|
          Payments::ExpireCheckoutSessionJob.perform_later(attempt.id)
        end
      end
    end
  end
end
