module Payments
  module Providers
    # A local stand-in for Stripe Checkout (architecture/12-payment-
    # confirmation-states.md §5.7).
    #
    # It stores sessions in process memory and never confirms a booking.
    # `POST /bookings/pay` records the payment, signs an event, and either
    # delivers it before the redirect (`webhook_first`, the default) or holds
    # it until the next request (`redirect_first`). The booking stays
    # `pending_payment` until the webhook path reconciles it, so development
    # exercises the same race as production.
    class Stub
      PREFIX = "cs_stub_"

      class << self
        def sessions
          @sessions ||= {}
        end

        def mutex
          @mutex ||= Mutex.new
        end
      end

      def initialize
        @held_events = []
      end

      attr_reader :held_events

      def create_session(booking:)
        id = PREFIX + SecureRandom.urlsafe_base64(24)
        expires_at = [ booking.pending_expires_at, 24.hours.from_now ].compact.min

        self.class.mutex.synchronize do
          self.class.sessions[id] = {
            "id" => id,
            "booking_id" => booking.id,
            "url" => stub_url(id),
            "success_url" => success_url(id),
            "cancel_url" => cancel_url(booking),
            "client_reference_id" => booking.id,
            "status" => "open",
            "payment_status" => "unpaid",
            "payment_intent_id" => nil,
            "amount_total" => minor_units(booking.total),
            "currency" => booking.currency.downcase,
            "expires_at" => expires_at,
            "order" => order
          }
        end

        snapshot(id)
      end

      # Returns nil only when the session does not exist. An open session
      # past `expires_at` is marked expired, like Stripe does.
      def retrieve_session(session_id:)
        synchronize_session(session_id) do |record|
          if record["status"] == "open" && record["expires_at"].present? && record["expires_at"] <= Time.current
            record["status"] = "expired"
          end
        end
        snapshot(session_id)
      end

      def expire_session(session_id:)
        synchronize_session(session_id) do |record|
          record["status"] = "expired" unless record["payment_status"] == "paid"
        end
        nil
      end

      def parse_event(payload:, signature:)
        raise Payments::ProviderError, "invalid signature" unless WebhookSignature.valid?(payload, signature)

        data = JSON.parse(payload)
        object = data.dig("data", "object") || {}
        event = Payments::Event.new(
          id: data["id"],
          type: data["type"],
          payload: data,
          snapshot: snapshot_from_object(object, event_id: data["id"], event_type: data["type"])
        )
        event
      end

      # Not part of the provider interface: the local checkout page calls
      # this. The Stripe adapter does not implement it.
      def complete_session(session_id, outcome: :paid)
        record = synchronize_session(session_id) { |r| apply_outcome(r, outcome) }
        return nil if record.nil?

        payload = event_payload(record, outcome)
        enqueue_or_deliver(payload, record["order"])
        snapshot(session_id)
      end

      # Delivers any held event. The local page calls this on the next
      # request; tests call it directly.
      def flush
        events = @held_events.dup
        @held_events.clear
        events.each { |payload| WebhookDelivery.deliver(payload) }
      end

      private

      def synchronize_session(session_id)
        self.class.mutex.synchronize do
          record = self.class.sessions[session_id]
          next nil if record.nil?

          yield record if block_given?
          record
        end
      end

      def snapshot(session_id)
        record = self.class.sessions[session_id]
        return nil if record.nil?

        Payments::CheckoutSession.new(
          id: record["id"],
          url: record["url"],
          success_url: record["success_url"],
          cancel_url: record["cancel_url"],
          client_reference_id: record["client_reference_id"],
          expires_at: record["expires_at"],
          status: record["status"],
          payment_status: record["payment_status"],
          payment_intent_id: record["payment_intent_id"],
          amount_total: record["amount_total"],
          currency: record["currency"]
        )
      end

      def snapshot_from_object(object, event_id: nil, event_type: nil)
        Payments::CheckoutSession.new(
          id: object["id"],
          status: object["status"],
          payment_status: object["payment_status"],
          payment_intent_id: object["payment_intent"],
          client_reference_id: object["client_reference_id"],
          amount_total: object["amount_total"],
          currency: object["currency"],
          expires_at: object["expires_at"].present? ? Time.zone.at(object["expires_at"]) : nil,
          event_id: event_id,
          event_type: event_type
        )
      end

      def apply_outcome(record, outcome)
        case outcome.to_sym
        when :paid
          record["status"] = "complete"
          record["payment_status"] = "paid"
          record["payment_intent_id"] ||= "pi_stub_#{SecureRandom.hex(8)}"
        when :async_succeeded
          record["status"] = "complete"
          record["payment_status"] = "paid"
        when :async_failed
          record["status"] = "complete"
          record["payment_status"] = "unpaid"
        when :amount_mismatch
          record["status"] = "complete"
          record["payment_status"] = "paid"
          record["amount_total"] = record["amount_total"].to_i + 100
        when :expired
          record["status"] = "expired"
        end
      end

      def event_payload(record, outcome)
        type = case outcome.to_sym
        when :async_succeeded then "checkout.session.async_payment_succeeded"
        when :async_failed then "checkout.session.async_payment_failed"
        when :expired then "checkout.session.expired"
        else "checkout.session.completed"
        end

        {
          "id" => "evt_stub_#{SecureRandom.hex(12)}",
          "type" => type,
          "data" => {
            "object" => {
              "id" => record["id"],
              "object" => "checkout.session",
              "status" => record["status"],
              "payment_status" => record["payment_status"],
              "payment_intent" => record["payment_intent_id"],
              "client_reference_id" => record["client_reference_id"],
              "amount_total" => record["amount_total"],
              "currency" => record["currency"],
              "expires_at" => record["expires_at"]&.to_i
            }
          }
        }
      end

      def enqueue_or_deliver(payload, order)
        if order.to_s == "redirect_first"
          @held_events << payload
        else
          WebhookDelivery.deliver(payload)
        end
      end

      def order
        ENV.fetch("PAYMENTS_STUB_ORDER", "webhook_first")
      end

      def minor_units(amount)
        (BigDecimal(amount.to_s) * 100).round
      end

      def helpers
        Rails.application.routes.url_helpers
      end

      def stub_url(id)
        helpers.stub_booking_payment_path(session_id: id)
      end

      def success_url(id)
        helpers.booking_payment_return_path(session_id: id)
      end

      def cancel_url(booking)
        helpers.availability_lodge_path(
          booking.lodge_id,
          start_date: booking.start_date&.iso8601,
          end_date: booking.end_date&.iso8601
        )
      end
    end
  end
end
