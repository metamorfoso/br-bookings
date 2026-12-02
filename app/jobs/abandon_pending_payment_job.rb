# Expires lapsed `pending_payment` holds (domain §4.4).
#
# The behaviour lives in `AbandonStaleHolds` so it can be tested without job
# infrastructure; this wrapper only wires the recurring schedule to it.
class AbandonPendingPaymentJob < ApplicationJob
  # @return [Array<String>] the ids abandoned by this run
  def perform
    AbandonStaleHolds.new.call
  end
end
