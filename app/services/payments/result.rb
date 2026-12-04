module Payments
  # The processor-agnostic outcome of a capture attempt (§7).
  #
  # A processor returns this; `Capture` decides whether the booking can be
  # confirmed. Keeping the result a plain value object means the stub and a
  # future hosted provider are interchangeable.
  class Result
    attr_reader :status, :processor, :external_id, :stub_reason, :raw_response

    # @param status [Symbol] :succeeded or :failed
    # @param processor [Symbol] :stub or :stripe
    # @param external_id [String, nil]
    # @param stub_reason [String, nil]
    # @param raw_response [Hash]
    def initialize(status:, processor:, external_id: nil, stub_reason: nil, raw_response: {})
      @status = status
      @processor = processor
      @external_id = external_id
      @stub_reason = stub_reason
      @raw_response = raw_response
    end

    def succeeded?
      status == :succeeded
    end
  end
end
