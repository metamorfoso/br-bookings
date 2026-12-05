module Payments
  # A verified provider webhook event
  # (architecture/12-payment-confirmation-states.md §5.7).
  #
  # `snapshot` is the Checkout Session carried by the event. It is the
  # authoritative fulfillment input; the return page's retrieve is only the
  # fast path.
  class Event
    attr_reader :id, :type, :snapshot, :payload

    def initialize(id:, type:, snapshot:, payload: {})
      @id = id
      @type = type
      @snapshot = snapshot
      @payload = payload
    end

    def checkout_session_id
      snapshot&.id
    end
  end
end
