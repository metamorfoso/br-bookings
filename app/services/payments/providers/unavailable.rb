module Payments
  module Providers
    # The provider used when payment is not configured. `start` renders the
    # unavailable page instead of calling it.
    class Unavailable
      def create_session(booking:)
        raise Payments::ServiceError, "Payment is not configured"
      end

      def retrieve_session(session_id:)
        nil
      end

      def expire_session(session_id:)
        nil
      end

      def parse_event(payload:, signature:)
        raise Payments::ProviderError, "Payment is not configured"
      end
    end
  end
end
