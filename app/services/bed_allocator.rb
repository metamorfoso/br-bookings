# Allocates the physical beds a booking occupies (domain §4.6).
#
# The rule, in full:
#
# > For each entry in the request, take that many free beds **of that
# > kind**. Within a kind, take the smallest-capacity beds first, so the
# > rule is deterministic and explainable.
#
# Two properties of that rule matter and are easy to get wrong:
#
# 1. **The kind is the member's choice, not the system's.** The allocator
#    never sorts across kinds, and never substitutes a bed of another
#    kind. A member who asked for a double and two bunks gets exactly
#    that — a request for one bunk and two people is refused even when a
#    double sits free, because the check validates *the member's own
#    selection* rather than a choice the system made for them
#    (domain §11.16, §11.21).
#
# 2. **A shortage is a refusal, not a reduction.** If two doubles were
#    asked for and one is free, the booking is refused with an
#    explanation. It does not quietly become one double (domain §4.6).
#
# `party_size` constrains the allocation; it does not drive it. The check
# is `party_size <= sum(capacity of the allocated beds)`. It may be less
# — one person in a double bed — and may never be more.
#
# The allocator reads availability and writes `BedAssignment` rows. It
# does not take a lock itself: the caller holds the lodge-scoped lock
# around the check-and-write, so that the availability read and the write
# see the same world (domain §4.5).
class BedAllocator
  # @param booking [Booking] the booking whose beds are being allocated
  # @param availability [Availability::BedAvailability] the availability
  #   to allocate against
  # @param resolver [TargetResolver] the resolver that produced the groups
  def initialize(booking:, availability:, resolver: nil)
    @booking = booking
    @availability = availability
    @resolver = resolver || TargetResolver.new(booking)
  end

  attr_reader :booking, :availability, :resolver

  # The beds this booking occupies.
  #
  # @raise [BedRequestUnfulfillable] when a kind cannot be fulfilled
  # @raise [PartyTooLarge] when the party does not fit the chosen beds
  # @return [Array<Bed>]
  def allocate
    allocated = []

    resolver.request_groups.each do |group|
      allocated.concat(allocate_group(group))
    end

    validate_capacity!(allocated)

    allocated
  end

  # Writes the `BedAssignment` rows for a set of beds: one row per bed
  # per night (domain §3.10).
  #
  # The rows are frozen. They are never reassigned — a bed deactivated
  # later, or a bed added to the lodge, does not change an existing
  # booking's hold (domain §3.10).
  #
  # @param beds [Array<Bed>]
  # @return [Array<BedAssignment>]
  def write_assignments!(beds)
    rows = beds.flat_map do |bed|
      availability.nights.map do |night|
        { booking_id: booking.id, bed_id: bed.id, night_date: night }
      end
    end

    return [] if rows.empty?

    BedAssignment.insert_all!(rows)
    BedAssignment.where(booking_id: booking.id).to_a
  end

  private

  # Fulfils one request group.
  def allocate_group(group)
    return allocate_whole_lodge(group) if group.whole_lodge?

    candidates = availability.free_beds.select { |bed| bed.kind == group.bed_kind }

    if candidates.size < group.bed_count
      raise BedRequestUnfulfillable.new(
        bed_kind: group.bed_kind,
        requested_count: group.bed_count,
        available_count: candidates.size
      )
    end

    # Smallest capacity first, then by id so the choice is deterministic
    # and explainable (domain §4.6).
    candidates.sort_by { |bed| [ bed.capacity, bed.id ] }.first(group.bed_count)
  end

  # A whole-lodge booking takes every active bed, so it is bookable only
  # when every one of them is free (domain §4.5). A closed bed or a bed
  # already held by another booking blocks the whole request; without
  # this check the write would collide with the unique index (or, for a
  # closure, quietly book a closed bed).
  def allocate_whole_lodge(group)
    available = group.beds.count { |bed| availability.free?(bed) }

    return group.beds if available == group.bed_count

    raise WholeLodgeUnavailable.new(
      lodge: booking.lodge,
      requested_count: group.bed_count,
      available_count: available
    )
  end

  # The party must fit the beds it resolves to (domain §4.6).
  def validate_capacity!(beds)
    capacity = beds.sum(&:capacity)

    return if booking.party_size <= capacity

    raise PartyTooLarge.new(party_size: booking.party_size, capacity: capacity)
  end
end
