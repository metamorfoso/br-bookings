module Payments
  # The provider-side checkout handle, shaped like a Stripe Checkout Session
  # (architecture/12-payment-confirmation-states.md §4).
  #
  # This is the adapter boundary: `Providers::Stripe`, `Providers::Stub`, and
  # `Providers::Fake` all return this value object, so every caller reads the
  # same fields a real Stripe integration exposes.
  #
  #   id                  cs_... (opaque, safe to put in a URL)
  #   status              open, complete, expired
  #   url                 hosted provider page
  #   success_url         where the provider sends the browser after paying
  #   cancel_url          where the provider sends the browser after cancelling
  #   client_reference_id our booking id, used by the webhook to reconcile
  #   expires_at          when the provider page stops accepting payment
  #   payment_status      unpaid, paid, no_payment_required
  #   payment_intent_id   provider payment id, when present
  #   amount_total        integer minor units, compared with the booking total
  #   currency            provider currency, compared with the booking currency
  #
  # The raw booking token is deliberately absent. Stripe never sees it.
  class CheckoutSession
    attr_reader :id, :booking, :url, :success_url, :cancel_url,
                :client_reference_id, :expires_at, :status, :payment_status,
                :payment_intent_id, :amount_total, :currency, :event_id,
                :event_type

    def initialize(id:, booking: nil, url: nil, success_url: nil, cancel_url: nil,
                   client_reference_id: nil, expires_at: nil, status: nil,
                   payment_status: nil, payment_intent_id: nil, amount_total: nil,
                   currency: nil, event_id: nil, event_type: nil)
      @id = id
      @booking = booking
      @url = url
      @success_url = success_url
      @cancel_url = cancel_url
      @client_reference_id = client_reference_id
      @expires_at = expires_at
      @status = status
      @payment_status = payment_status
      @payment_intent_id = payment_intent_id
      @amount_total = amount_total
      @currency = currency
      @event_id = event_id
      @event_type = event_type
    end

    def paid?
      payment_status == "paid"
    end

    def complete?
      status == "complete"
    end

    def open?
      status == "open"
    end

    def expired?
      status == "expired"
    end
  end
end
