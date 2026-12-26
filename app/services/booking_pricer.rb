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
# Pricing writes one `status_changed` event whose diff carries
# `base_price`, `discount_amount` and `total`. The event is written here
# rather than by the `Booking` `after_update` callback because a draft is
# not audited (decision D2 in
# architecture/07-cancellation-services-plan.md), while pricing is a
# business fact that must reach the trail. The two snapshot blobs and their
# version columns are excluded from the diff (decision D7 in
# architecture/06-pricing-services-plan.md).
class BookingPricer
  # @param booking [Booking] the draft booking to price
  # @param beds [Array<Bed>, nil] allocated beds in allocation order. When
  #   omitted, the booking's assigned beds are used.
  def initialize(booking, beds: nil, rooms: nil)
    @booking = booking
    @beds = beds
    @rooms = rooms
  end

  attr_reader :booking

  # @raise [BookingNotPriceable] when the booking is not a draft
  # @raise [AlreadyPriced] when the booking already carries a snapshot
  # @raise [FlatRateUnsupported] when a flat-rate override is set
  # @raise [PricingServiceError] when the booking cannot be priced
  # @return [Booking] the booking, now priced and with line items
  def call
    guard!

    result = Pricing::Calculator.new(
      booking,
      beds: @beds || allocated_beds,
      rooms: @rooms || allocated_rooms
    ).call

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

    record_audit_event!
    booking
  end

  private

  def guard!
    raise BookingNotPriceable.new(booking: booking) unless booking.draft?
    raise AlreadyPriced.new(booking: booking) if booking.priced?
    raise FlatRateUnsupported.new(booking: booking) if booking.flat_rate_override.present?
  end

  # Records the pricing fact explicitly, because the Booking callback skips
  # drafts. The diff keeps the three totals and drops the snapshot blobs,
  # exactly as the callback used to (D7 in 06-pricing-services-plan.md).
  def record_audit_event!
    changes = booking.saved_changes.except(
      "updated_at",
      *Booking::DERIVED_SNAPSHOT_FIELDS
    )

    booking.record_event(:status_changed, diff: BookingEvent.build_diff(changes))
  end

  # The same allocation order the allocator produced. The pricer only
  # queries when the caller did not supply the beds, which keeps tests
  # that hand-write assignments simple.
  def allocated_beds
    booking.beds.distinct.order(:capacity, :id).to_a
  end

  def allocated_rooms
    booking.rooms.distinct.order(:id).to_a
  end
end
