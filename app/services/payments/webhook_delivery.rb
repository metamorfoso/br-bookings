module Payments
  # Posts a signed provider event to our own webhook endpoint. Used only by
  # the developmental providers (stub and fake); production Stripe delivers
  # over the network.
  #
  # Running the app in process means the signature check, the inbox, and the
  # job enqueue all execute exactly as they do in production.
  module WebhookDelivery
    class << self
      def deliver(payload, secret: WebhookSignature.secret)
        body = payload.to_json

        Rack::MockRequest.new(Rails.application).post(
          "http://localhost/webhooks/stripe",
          input: body,
          "CONTENT_TYPE" => "application/json",
          "HTTP_HOST" => "localhost",
          "SERVER_NAME" => "localhost",
          "HTTP_STRIPE_SIGNATURE" => WebhookSignature.sign(body)
        )
      end
    end
  end
end
