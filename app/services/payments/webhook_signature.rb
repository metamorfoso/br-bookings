module Payments
  # HMAC signing shared by the dev stub and the test fake. The webhook path
  # runs the same signature check in every environment, so the local
  # providers cannot accidentally bypass it.
  module WebhookSignature
    DEFAULT_SECRET = "whsec_local_development_only".freeze

    class << self
      def secret
        ENV.fetch("PAYMENTS_WEBHOOK_SECRET", DEFAULT_SECRET)
      end

      def sign(body)
        "v1=#{OpenSSL::HMAC.hexdigest("SHA256", secret, body.to_s)}"
      end

      def valid?(body, signature)
        return false if signature.blank?

        expected = sign(body)
        return false unless signature.to_s.bytesize == expected.bytesize

        ActiveSupport::SecurityUtils.secure_compare(expected, signature.to_s)
      end
    end
  end
end
