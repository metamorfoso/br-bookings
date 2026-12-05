module Webhooks
  # Stripe's authoritative fulfilment path
  # (architecture/12-payment-confirmation-states.md §7.3).
  #
  # Verify the signature against the raw body, insert the event as a dedupe
  # key, enqueue exactly once, and return 200. The inbox row is the durable
  # record; the queue is an optimization, so a crash between insert and
  # enqueue is recovered by `ReconcileCheckoutsJob`.
  class StripeController < ActionController::Base
    skip_forgery_protection

    def create
      event = Payments.provider.parse_event(
        payload: request.raw_post,
        signature: request.headers["Stripe-Signature"]
      )

      record = StripeEvent.create_or_find_by!(event_id: event.id) do |row|
        row.type = event.type
        row.checkout_session_id = event.checkout_session_id
        row.payload = event.payload
      end

      if record.previously_new_record?
        # Record provider truth now so the return page can show
        # `capture_pending` while the application job is still queued
        # (architecture/12-payment-confirmation-states.md §13.3 row 1). The
        # job re-records idempotently and then applies.
        record_provider_truth(event)
        Payments::ProcessPaymentJob.perform_later(record.id)
      end

      head :ok
    rescue Payments::ProviderError => e
      Rails.logger.warn("[payments] rejected webhook: #{e.message}")
      head :bad_request
    end

    private

    def record_provider_truth(event)
      attempt = CheckoutAttempt.find_by(session_id: event.checkout_session_id)
      return if attempt.nil? || event.snapshot.nil?

      attempt.with_lock { attempt.record_snapshot!(event.snapshot) }
    end
  end
end
