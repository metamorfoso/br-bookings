module Payments
  module Providers
    # An in-memory, scriptable provider for tests
    # (architecture/12-payment-confirmation-states.md §13.2).
    #
    # Each test scripts the fake before acting. It records every provider
    # call so a test can assert the status endpoint never retrieves and a
    # second handoff does not create a second session.
    class Fake
      attr_accessor :order
      attr_reader :calls, :delivered_events, :held_events

      def initialize
        @sessions = {}
        @held_events = []
        @delivered_events = []
        @calls = []
        @order = :webhook_first
        @fail_next_retrieve = false
        @drop_next_event = false
      end

      # --- Provider interface -------------------------------------------

      def create_session(booking:)
        @calls << { call: :create_session, booking_id: booking.id }

        id = "cs_fake_#{SecureRandom.hex(12)}"
        expires_at = [ booking.pending_expires_at, 24.hours.from_now ].compact.min
        @sessions[id] = {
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
          "expires_at" => expires_at
        }
        snapshot(id)
      end

      def retrieve_session(session_id:)
        @calls << { call: :retrieve_session, session_id: session_id }

        if @fail_next_retrieve || ENV["PAYMENTS_FAKE_TIMEOUT"] == "1"
          @fail_next_retrieve = false
          raise Payments::ProviderError, "provider timeout"
        end

        record = @sessions[session_id]
        return nil if record.nil?

        if record["status"] == "open" && record["expires_at"].present? && record["expires_at"] <= Time.current
          record["status"] = "expired"
        end

        snapshot(session_id)
      end

      def expire_session(session_id:)
        @calls << { call: :expire_session, session_id: session_id }
        record = @sessions[session_id]
        record["status"] = "expired" if record && record["payment_status"] != "paid"
        nil
      end

      def parse_event(payload:, signature:)
        raise Payments::ProviderError, "invalid signature" unless WebhookSignature.valid?(payload, signature)

        data = JSON.parse(payload)
        object = data.dig("data", "object") || {}
        Payments::Event.new(
          id: data["id"],
          type: data["type"],
          payload: data,
          snapshot: snapshot_from_object(object, event_id: data["id"], event_type: data["type"])
        )
      end

      # --- Local checkout controls --------------------------------------

      def complete_session(session_id, outcome: :paid)
        case outcome.to_sym
        when :expired
          expire!(session_id)
        else
          pay!(session_id, outcome: outcome)
        end
      end

      def pay!(session_id, outcome: :paid)
        record = @sessions.fetch(session_id)
        apply_outcome(record, outcome)
        deliver(event_payload(record, outcome))
        snapshot(session_id)
      end

      def expire!(session_id)
        record = @sessions.fetch(session_id)
        record["status"] = "expired"
        deliver(event_payload(record, :expired))
        snapshot(session_id)
      end

      # Loses one delivery.
      def drop_next_event
        @drop_next_event = true
      end

      # Raises `ProviderError` once on the next retrieve.
      def fail_next_retrieve
        @fail_next_retrieve = true
      end

      # Posts held events, signed, through the real webhook path.
      def flush
        events = @held_events.dup
        @held_events.clear
        events.each do |payload|
          @delivered_events << payload
          WebhookDelivery.deliver(payload)
        end
      end

      def held_event_count
        @held_events.length
      end

      def sessions
        @sessions
      end

      private

      def deliver(payload)
        if @drop_next_event
          @drop_next_event = false
          return
        end

        if order.to_s == "redirect_first"
          @held_events << payload
        else
          @delivered_events << payload
          WebhookDelivery.deliver(payload)
        end
      end

      def apply_outcome(record, outcome)
        case outcome.to_sym
        when :paid
          record["status"] = "complete"
          record["payment_status"] = "paid"
          record["payment_intent_id"] ||= "pi_fake_#{SecureRandom.hex(8)}"
        when :async_succeeded
          record["status"] = "complete"
          record["payment_status"] = "paid"
          record["payment_intent_id"] ||= "pi_fake_#{SecureRandom.hex(8)}"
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
          "id" => "evt_fake_#{SecureRandom.hex(12)}",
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

      def snapshot(session_id)
        record = @sessions[session_id]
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
