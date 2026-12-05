module Payments
  # The periodic backstop (architecture/12-payment-confirmation-states.md
  # §7.4). It runs every minute and makes four passes:
  #
  # 1. Re-enqueue unprocessed inbox rows (a crash between insert and enqueue).
  # 2. Poll `complete/unpaid` attempts while the booking still waits.
  # 3. Apply paid attempts whose application is still pending.
  # 4. Expire open attempts whose session outlived the hold.
  class ReconcileCheckoutsJob < ApplicationJob
    queue_as :default

    STUCK_EVENT_AFTER = 2.minutes
    POLL_AFTER = 2.minutes
    APPLY_AFTER = 1.minute
    EXPIRED_AFTER = 5.minutes

    def perform(now: Time.current)
      retry_stuck_events(now)
      poll_complete_unpaid(now)
      apply_pending(now)
      expire_open(now)
    end

    private

    def retry_stuck_events(now)
      StripeEvent.unprocessed.where(created_at: ...(now - STUCK_EVENT_AFTER)).find_each do |event|
        Payments::ProcessPaymentJob.perform_later(event.id)
      end
    end

    def poll_complete_unpaid(now)
      CheckoutAttempt
        .where(outcome: :pending, provider_status: :complete)
        .where(updated_at: ...(now - POLL_AFTER))
        .find_each do |attempt|
          next unless attempt.booking.pending_payment?

          reconcile(attempt)
        end
    end

    def apply_pending(now)
      CheckoutAttempt
        .where(outcome: :paid, application: :pending)
        .where(updated_at: ...(now - APPLY_AFTER))
        .find_each { |attempt| Payments::ApplyPaidAttempt.new(attempt).call }
    end

    def expire_open(now)
      CheckoutAttempt
        .where(outcome: :pending, provider_status: :open)
        .where(provider_expires_at: ...(now - EXPIRED_AFTER))
        .find_each do |attempt|
          reconcile(attempt)
          if attempt.reload.outcome_pending? || attempt.reload.outcome_expired?
            Payments::ExpireCheckoutSessionJob.perform_later(attempt.id)
          end
        end
    end

    def reconcile(attempt)
      Payments::ReconcileAttempt.new(attempt).call
    rescue Payments::ProviderError => e
      Rails.logger.warn("[payments] reconcile failed for #{attempt.session_id}: #{e.message}")
    end
  end
end
