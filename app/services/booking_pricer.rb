# Persists the pricing engine's result for a booking (domain §4.4, §4.5,
# §6.1, §6.2).
#
# `Pricing::Calculator` is pure; this service is the only writer. It runs
# inside the caller's transaction — `BookingSubmitter` calls it after bed
# allocation and before the state transition — so a pricing failure rolls
# back the bed assignments and leaves the booking untouched in `draft`.
#
# ## Written once
#
# The snapshot is a frozen record. Pricing a booking that already carries
# one, or one that is no longer a draft, is refused rather than silently
# re-priced (decision in architecture/06-pricing-services-plan.md §5.11).
# A rolled-back submit takes its snapshot with it, so a retry sees an
# unpriced draft.
#
# ## Audit
#
# The `Booking` `after_update` callback records one `status_changed` event
# whose diff carries `base_price`, `discount_amount` and `total`. The two
# snapshot blobs and their version columns are excluded from the automatic
# diff (decision D7).
class BookingPricer
  # @param booking [Booking] the draft booking to price
  # @param beds [Array<Bed>, nil] allocated beds in allocation order. When
  #   omitted, the booking's assigned beds are used.
  def initialize(booking, beds: nil)
    @booking = booking
    @beds = beds
  end

  attr_reader :booking

  # @raise [BookingNotPriceable] when the booking is not a draft
  # @raise [AlreadyPriced] when the booking already carries a snapshot
  # @raise [FlatRateUnsupported] when a flat-rate override is set
  # @raise [PricingServiceError] when the booking cannot be priced
  # @return [Booking] the booking, now priced and with line items
  def call
    guard!

    result = Pricing::Calculator.new(booking, beds: @beds || allocated_beds).call

    booking.update!(
      base_price: result.base_price,
      discount_amount: result.discount_amount,
      total: result.total,
      pricing_snapshot: result.snapshot,
      discount_snapshot: result.discount_snapshot,
      pricing_snapshot_version: Pricing::SnapshotBuilder::SNAPSHOT_VERSION,
      discount_snapshot_version: Pricing::SnapshotBuilder::SNAPSHOT_VERSION
    )

    result.line_items.each { |attributes| booking.line_items.create!(attributes) }

    booking
  end

  private

  def guard!
    raise BookingNotPriceable.new(booking: booking) unless booking.draft?
    raise AlreadyPriced.new(booking: booking) if booking.priced?
    raise FlatRateUnsupported.new(booking: booking) if booking.flat_rate_override.present?
  end

  # The same allocation order the allocator produced. The pricer only
  # queries when the caller did not supply the beds, which keeps tests
  # that hand-write assignments simple.
  def allocated_beds
    booking.beds.distinct.order(:capacity, :id).to_a
  end
end
