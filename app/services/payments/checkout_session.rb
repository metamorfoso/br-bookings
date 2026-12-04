module Payments
  # The provider-side checkout handle, shaped like a Stripe Checkout Session
  # (architecture/10-payments-plan.md §7).
  #
  # The stub returns this value object so the handoff, the provider page, and
  # the return route are written against the same fields a real Stripe
  # integration exposes:
  #
  #   id                  cs_... (opaque, safe to put in a URL)
  #   url                 hosted provider page
  #   success_url         where the provider sends the browser after paying
  #   cancel_url          where the provider sends the browser after cancelling
  #   client_reference_id our booking id, used by the webhook to reconcile
  #   expires_at          when the provider page stops accepting payment
  #   payment_status      "unpaid" or "paid"
  #
  # The raw booking token is deliberately absent. Stripe never sees it.
  class CheckoutSession
    attr_reader :id, :booking, :url, :success_url, :cancel_url,
                :client_reference_id, :expires_at, :payment_status

    def initialize(id:, booking:, url:, success_url:, cancel_url:,
                   client_reference_id:, expires_at:, payment_status:)
      @id = id
      @booking = booking
      @url = url
      @success_url = success_url
      @cancel_url = cancel_url
      @client_reference_id = client_reference_id
      @expires_at = expires_at
      @payment_status = payment_status
    end

    def paid?
      payment_status == "paid"
    end
  end
end
