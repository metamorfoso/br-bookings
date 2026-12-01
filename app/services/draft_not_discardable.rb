# Raised when a draft carries something a draft should never carry:
# audit events, a price snapshot, bed assignments, line items, payments, or
# a cancellation record. The discard is refused rather than cascading, so
# a bug cannot silently delete money or occupancy evidence.
class DraftNotDiscardable < CancellationServiceError
  attr_reader :booking, :relation

  def initialize(booking: nil, relation: nil)
    @booking = booking
    @relation = relation
    super(relation ? "This draft cannot be discarded because it has #{relation}." : "This booking is not a discardable draft.")
  end
end
