# Releases a booking's beds and moves it to a status that no longer holds
# them (domain §4.4).
#
# The AASM transitions `cancel`, `decline` and `abandon` move the state
# graph and record an audit event; they do not know that beds must come
# back. This service is where the two are connected, in one transaction,
# so a booking can never be `cancelled` while still holding beds.
#
# The `requested` / `cancelled` events come from the state machine; the
# `beds_released` event comes from the release. Together they tell the
# whole story: the booking was cancelled, and the beds came back.
class BookingReleaser
  # @param booking [Booking] the booking to release
  def initialize(booking)
    @booking = booking
  end

  attr_reader :booking

  # Releases the booking's beds and cancels it.
  #
  # @return [Booking]
  def cancel!
    transition! { booking.cancel! }
  end

  # Releases the booking's beds and abandons it — the payment failed, or
  # the hold window lapsed (domain §4.4).
  #
  # @return [Booking]
  def abandon!
    transition! { booking.abandon! }
  end

  # Releases the booking's beds because an admin declined it (domain §4.4).
  #
  # @return [Booking]
  def decline!
    transition! { booking.decline! }
  end

  private

  def transition!(&block)
    Booking.transaction do
      block.call
      BedRelease.new(booking).call
    end

    booking
  end
end
