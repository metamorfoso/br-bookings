module Payments
  # A processor with no I/O that always succeeds (§7). It exists so the
  # payment flow can be exercised end to end without a provider.
  class StubProcessor
    REASON = "auto-approved (stub)".freeze

    # @param booking [Booking]
    # @return [Payments::Result]
    def call(booking)
      Result.new(
        status: :succeeded,
        processor: :stub,
        external_id: "stub:#{booking.id}",
        stub_reason: REASON,
        raw_response: { "stub" => true, "reason" => REASON }
      )
    end
  end
end
