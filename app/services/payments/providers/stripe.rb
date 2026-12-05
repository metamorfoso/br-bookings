module Payments
  module Providers
    # The production provider (architecture/12-payment-confirmation-states.md
    # §5.7).
    #
    # This is the only file allowed to reference the Stripe SDK. It converts
    # Stripe's integer minor units into the same `Payments::CheckoutSession`
    # the other adapters return. A 5 second timeout keeps the return page's
    # single bounded retrieve from hanging a request.
    class Stripe
      TIMEOUT = 5

      def create_session(booking:)
        session = client::Checkout::Session.create(
          {
            mode: "payment",
            submit_type: "book",
            client_reference_id: booking.id,
            customer_email: booking.contact_email,
            metadata: {
              booking_id: booking.id,
              booking_reference: booking.reference
            },
            line_items: [ {
              quantity: 1,
              price_data: {
                currency: booking.currency.downcase,
                unit_amount: minor_units(booking.total),
                product_data: { name: "Beds at #{booking.lodge.name}" }
              }
            } ],
            success_url: "#{helpers.booking_payment_return_url}?session_id={CHECKOUT_SESSION_ID}",
            cancel_url: helpers.availability_lodge_url(
              booking.lodge_id,
              start_date: booking.start_date&.iso8601,
              end_date: booking.end_date&.iso8601
            ),
            expires_at: expires_at_for(booking)
          },
          { api_key: api_key, timeout: TIMEOUT, max_network_retries: 0 }
        )

        to_snapshot(session, booking: booking)
      rescue ::Stripe::StripeError => e
        raise Payments::ProviderError, e.message
      end

      def retrieve_session(session_id:)
        session = client::Checkout::Session.retrieve(
          session_id,
          { api_key: api_key, timeout: TIMEOUT, max_network_retries: 0 }
        )
        to_snapshot(session)
      rescue ::Stripe::InvalidRequestError => e
        raise Payments::ProviderError, e.message unless e.message.to_s.include?("No such checkout.session")

        nil
      rescue ::Stripe::StripeError => e
        raise Payments::ProviderError, e.message
      end

      def expire_session(session_id:)
        client::Checkout::Session.expire(
          session_id,
          { api_key: api_key, timeout: TIMEOUT, max_network_retries: 0 }
        )
        nil
      rescue ::Stripe::InvalidRequestError => e
        raise Payments::ProviderError, e.message unless e.message.to_s.include?("already expired")

        nil
      rescue ::Stripe::StripeError => e
        raise Payments::ProviderError, e.message
      end

      def parse_event(payload:, signature:)
        event = client::Webhook.construct_event(payload, signature, webhook_secret)
        object = event.data.object

        Payments::Event.new(
          id: event.id,
          type: event.type,
          payload: payload.is_a?(String) ? JSON.parse(payload) : payload,
          snapshot: to_snapshot(object, event_id: event.id, event_type: event.type)
        )
      rescue ::Stripe::SignatureVerificationError => e
        raise Payments::ProviderError, e.message
      rescue ::Stripe::StripeError => e
        raise Payments::ProviderError, e.message
      end

      private

      def client
        require "stripe"
        ::Stripe
      rescue LoadError
        raise Payments::ProviderError, "Stripe SDK is not installed"
      end

      def api_key
        ENV.fetch("STRIPE_SECRET_KEY")
      end

      def webhook_secret
        ENV.fetch("STRIPE_WEBHOOK_SECRET")
      end

      def to_snapshot(session, booking: nil)
        Payments::CheckoutSession.new(
          id: session.id,
          booking: booking,
          url: session.url,
          success_url: session.success_url,
          cancel_url: session.cancel_url,
          client_reference_id: session.client_reference_id,
          expires_at: session.expires_at.present? ? Time.zone.at(session.expires_at) : nil,
          status: session.status,
          payment_status: session.payment_status,
          payment_intent_id: session.payment_intent.is_a?(String) ? session.payment_intent : session.payment_intent&.id,
          amount_total: session.amount_total,
          currency: session.currency
        )
      end

      def expires_at_for(booking)
        expiry = [ booking.pending_expires_at, 24.hours.from_now ].compact.min
        # Stripe rejects a session shorter than 30 minutes. The 32 minute
        # hold keeps the margin (§11); a booking with less left never starts.
        [ expiry, 30.minutes.from_now ].max.to_i
      end

      def minor_units(amount)
        (BigDecimal(amount.to_s) * 100).round
      end

      def helpers
        Rails.application.routes.url_helpers
      end
    end
  end
end
