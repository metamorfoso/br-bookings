# Submits a booking: allocates its beds, prices it, holds the beds, and
# moves it out of draft (domain §4.4, §4.5, §6).
#
# This service owns the seam that the model layer deliberately left open.
# The `Booking#submit` AASM transition moves the state graph and records
# the audit event; it does not know how beds are allocated. The service
# is what connects the two, and it does so in one transaction.
#
# ## Ordering
#
# Allocation happens **before** pricing, and pricing **before** the state
# transition. If the request cannot be fulfilled, the booking stays in
# `draft`, no `BedAssignment` rows are written, and no `requested` event is
# recorded — the audit trail shows no trace of a request that never
# existed. Pricing runs after allocation so the snapshot describes the
# beds actually held; if it fails, the transaction rolls back the
# assignments too. Were the order reversed, a refused booking would have
# been moved out of draft and had its `requested` event written before the
# refusal.
#
# ## The lock
#
# The lodge-scoped advisory lock is taken around the check-and-write
# (domain §4.5). The lock *serialises*; the availability check *produces
# the error*. A second request waits for the lock, re-runs the check, and
# that check fails — producing a domain error the caller can explain
# ("those beds were just taken"), rather than a unique-constraint
# violation naming a database index. The unique index on
# `(bed_id, night_date)` remains the correctness guarantee.
#
# One lock per lodge. Requests for different lodges proceed concurrently.
class BookingSubmitter
  # @param booking [Booking] the booking to submit
  # @param expected_total [Numeric, String, nil] the total the member saw in
  #   the quote. When supplied, the price computed under the lodge lock must
  #   match it or the submit is refused with `PriceChanged`
  #   (architecture/09-public-booking-flow-plan.md D6).
  def initialize(booking, expected_total: nil)
    @booking = booking
    @expected_total = expected_total
  end

  attr_reader :booking, :expected_total

  # Submits the booking.
  #
  # @raise [LodgeNotBookable] when the lodge's policy does not permit it
  # @raise [BedRequestUnfulfillable] when a requested kind is unavailable
  # @return [Booking] the booking, now holding beds
  def call
    Booking.transaction do
      with_lodge_lock do
        # A discard may have won the race while this request waited for the
        # lodge lock. Re-check under the lock so the loser gets a domain
        # error instead of writing assignments against a deleted booking
        # (decision D10 in architecture/07-cancellation-services-plan.md).
        ensure_submittable!
        allocation = allocator.allocate
        allocator.write_assignments!(allocation)
        # Pricing sees the units actually held, so `bed_capacities`,
        # `beds_occupied` and room ids in the snapshot are truthful. A
        # pricing failure rolls back the assignments and leaves the booking
        # in draft.
        BookingPricer.new(booking, beds: allocation.beds, rooms: allocation.rooms).call
        guard_expected_total!
        transition!
      end
    end

    booking
  end

  # The beds this booking holds, once submitted.
  #
  # @return [Array<Bed>]
  def allocated_beds
    booking.beds.distinct.order(:capacity, :id).to_a
  end

  private

  # Re-checks the row that may have been discarded while this request
  # waited for the lodge lock.
  def ensure_submittable!
    booking.reload
    raise BookingNotSubmittable.new(booking: booking) unless booking.draft?
  rescue ActiveRecord::RecordNotFound
    raise BookingNotSubmittable.new(booking: booking)
  end

  # The lock is taken on the lodge, not on the booking: the lodge is known
  # from the start and is the scope of the decision, because allocating
  # three beds at a lodge affects what is left for everyone else there
  # (domain §4.5).
  #
  # The lock is *transaction-scoped* (`pg_advisory_xact_lock`), and is
  # taken inside the transaction so that it runs on the same connection as
  # the reads and the writes. Two things follow, both wanted:
  #
  # 1. The lock is released by the commit or the rollback, so a failed
  #    allocation cannot leave a lodge locked.
  # 2. Only one connection is involved. The lock and the assignment rows
  #    are one atomic unit, which is what "the check and the write see the
  #    same world" means in practice.
  #
  # The alternative — a session-scoped lock taken on a second connection —
  # would hold a second connection from the pool for the duration of the
  # request, which is how a small pool gets exhausted under load.
  def with_lodge_lock(&block)
    Booking.with_advisory_lock!("lodge:#{booking.lodge_id}", transaction: true, &block)
  end

  # The final guard against a stale quote. It runs after pricing and before
  # the transition, so a mismatch rolls back the assignments, snapshot, line
  # items and pricing event, leaving a clean draft.
  def guard_expected_total!
    return if expected_total.nil?

    expected = Pricing::Amounts.round(expected_total)
    actual = Pricing::Amounts.round(booking.total)
    return if expected == actual

    raise PriceChanged.new(expected: expected, actual: actual)
  end

  def allocator
    @allocator ||= InventoryAllocator.new(
      booking: booking,
      bed_availability: Availability::BedAvailability.new(
        lodge: booking.lodge,
        start_date: booking.start_date,
        end_date: booking.end_date
      ),
      room_availability: Availability::RoomAvailability.new(
        lodge: booking.lodge,
        start_date: booking.start_date,
        end_date: booking.end_date
      )
    )
  end

  # Moves the booking out of draft and starts the hold window.
  def transition!
    if booking.product&.needs_approval
      booking.submit_for_approval!
      # A whole-lodge request awaiting a committee decision may wait
      # indefinitely, so its hold has no expiry (domain §4.4).
      booking.update!(pending_expires_at: nil)
    else
      booking.submit!
      # The hold window runs from entering `pending_payment`, not from
      # last activity (domain §4.4). It follows the payment mode: card
      # checkout is short, a bank transfer is days.
      booking.update!(pending_expires_at: Time.current + Payments.pending_hold_window)
    end
  end
end
