# Raised when a booking is no longer a draft by the time the submitter
# holds the lodge lock.
#
# This is the discard-vs-submit race (decision D10 in
# architecture/07-cancellation-services-plan.md): another request may have
# discarded the draft while this one waited for the lock. The submitter
# re-checks after taking the lock so the loser gets a domain error rather
# than writing assignments against a deleted booking.
class BookingNotSubmittable < BookingServiceError
  attr_reader :booking

  def initialize(booking: nil)
    @booking = booking
    super("This booking is no longer a draft and cannot be submitted.")
  end
end
