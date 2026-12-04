# Payment seam (architecture/10-payments-plan.md §7, §11).
#
# `Payments::Capture` is the only writer of succeeded charge Payments and the
# only caller of `Booking#confirm!` for a paid booking. The processor is
# pluggable; v1 ships a synchronous stub, and a real provider can return the
# same `Payments::Result` from a hosted checkout callback.
module Payments
  # The stub is a development/test convenience. It is never available in
  # production, even when `PAYMENT_PROCESSOR=stub` is set by mistake.
  def self.stub_enabled?
    ENV.fetch("PAYMENT_PROCESSOR", "manual") == "stub" && !Rails.env.production?
  end

  def self.stub_processor
    StubProcessor.new
  end
end
