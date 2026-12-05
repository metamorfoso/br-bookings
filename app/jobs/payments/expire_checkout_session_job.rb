module Payments
  # Expires an attempt's provider session and marks the attempt superseded
  # (architecture/12-payment-confirmation-states.md §5.2, §11).
  #
  # Runs after the creating transaction commits, so no path writes
  # `superseded_at` while holding the booking row. That keeps the
  # attempt-then-booking lock order deadlock-free.
  class ExpireCheckoutSessionJob < ApplicationJob
    queue_as :default

    def perform(attempt_id)
      attempt = CheckoutAttempt.find_by(id: attempt_id)
      return if attempt.nil?
      return if attempt.paid?

      begin
        Payments.provider.expire_session(session_id: attempt.session_id)
      rescue Payments::ProviderError => e
        Rails.logger.warn("[payments] could not expire session #{attempt.session_id}: #{e.message}")
      end

      attempt.update!(superseded_at: Time.current) if attempt.superseded_at.nil?
    end
  end
end
