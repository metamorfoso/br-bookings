module Payments
  # Raised when the provider cannot answer: a timeout, a connection failure,
  # or an HTTP error. It never means "the session does not exist"; that is
  # `nil`. Controllers map it to `provider_unavailable`, never to `invalid`.
  class ProviderError < StandardError
  end
end
