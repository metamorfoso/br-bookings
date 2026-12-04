module Payments
  # A local stand-in for Stripe Checkout Sessions (architecture/10-payments-
  # plan.md §7).
  #
  # Stripe stores the session server-side and gives the browser an opaque
  # `cs_...` id. The stub has no dashboard, so it stores the booking id in a
  # signed, expiring message instead. The id is still opaque and tamper-proof,
  # and it expires with the booking hold, which is the behaviour the real
  # session must have too.
  #
  # Nothing here is a bearer credential. The signed id resolves to a booking
  # and nothing else, exactly like `client_reference_id` on a Stripe session.
  class StubCheckout
    PREFIX = "cs_stub_".freeze
    PURPOSE = "payments/stub_checkout".freeze

    class << self
      # Mirrors `Stripe::Checkout::Session.create`. A real adapter returns the
      # same `Payments::CheckoutSession` from the Stripe response.
      #
      # @param booking [Booking]
      # @return [Payments::CheckoutSession]
      def create(booking)
        id = PREFIX + verifier.generate(
          { "booking_id" => booking.id },
          expires_at: booking.pending_expires_at || 24.hours.from_now,
          purpose: PURPOSE
        )

        session_for(booking, id)
      end

      # Mirrors retrieving a session by id. Returns nil for an unknown,
      # tampered, or expired id so the controller can answer 404.
      #
      # @param id [String, nil]
      # @return [Payments::CheckoutSession, nil]
      def find(id)
        return nil if id.blank? || !id.start_with?(PREFIX)

        payload = verifier.verified(id.delete_prefix(PREFIX), purpose: PURPOSE)
        return nil if payload.nil?

        booking = Booking.find_by(id: payload["booking_id"])
        booking && session_for(booking, id)
      rescue ActiveSupport::MessageVerifier::InvalidSignature
        nil
      end

      private

      def session_for(booking, id)
        helpers = Rails.application.routes.url_helpers

        CheckoutSession.new(
          id: id,
          booking: booking,
          url: helpers.stub_booking_payment_path(session_id: id),
          success_url: helpers.booking_payment_return_path(session_id: id),
          cancel_url: helpers.availability_lodge_path(
            booking.lodge_id,
            start_date: booking.start_date&.iso8601,
            end_date: booking.end_date&.iso8601
          ),
          client_reference_id: booking.id,
          expires_at: booking.pending_expires_at,
          payment_status: booking.confirmed? ? "paid" : "unpaid"
        )
      end

      def verifier
        @verifier ||= Rails.application.message_verifier("payments/stub_checkout")
      end
    end
  end
end
