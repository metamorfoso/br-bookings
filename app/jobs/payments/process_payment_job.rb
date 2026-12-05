module Payments
  # Applies one verified webhook event to its attempt
  # (architecture/12-payment-confirmation-states.md §7.3).
  #
  # A retry of the same event is a no-op. An event whose session has no
  # attempt is acknowledged and marked processed, so the inbox does not grow
  # without bound.
  class ProcessPaymentJob < ApplicationJob
    queue_as :default

    def perform(stripe_event_id)
      event = StripeEvent.find_by(id: stripe_event_id)
      return if event.nil? || event.processed?

      attempt = CheckoutAttempt.find_by(session_id: event.checkout_session_id)

      if attempt.nil?
        Rails.logger.info("[payments] webhook for unknown session #{event.checkout_session_id}")
        event.mark_processed!
        return
      end

      Payments::ReconcileAttempt.new(attempt, snapshot: snapshot_for(event)).call
      event.mark_processed!
    end

    private

    def snapshot_for(event)
      object = event.payload.dig("data", "object") || {}

      Payments::CheckoutSession.new(
        id: object["id"] || event.checkout_session_id,
        status: object["status"],
        payment_status: object["payment_status"],
        payment_intent_id: object["payment_intent"],
        client_reference_id: object["client_reference_id"],
        amount_total: object["amount_total"],
        currency: object["currency"],
        expires_at: object["expires_at"].present? ? Time.zone.at(object["expires_at"]) : nil,
        event_id: event.event_id,
        event_type: event.type
      )
    end
  end
end
