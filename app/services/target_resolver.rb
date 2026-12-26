# Resolves a booking's request to the concrete beds it should occupy
# (domain §4.5, §4.6).
#
# Two jobs, and they are separate on purpose:
#
# 1. **The policy gate.** The `Policy` decides what the lodge *offers*
#    (`allows_bed_target` / `allows_whole_target`). This is checked
#    before anything else, because no amount of availability makes an
#    unoffered product available (domain §3.6a).
#
# 2. **Target resolution.** What was asked for becomes a set of beds:
#
#    | `booking_kind` | Resolves to |
#    |---|---|
#    | `bed`   | the requested mix of kinds, fulfilled from the lodge's free beds |
#    | `lodge` | every active bed at the lodge |
#
# A whole-lodge booking has **no** request rows — "every bed at the
# lodge" is a rule, not a list the member composed (domain §3.9a). The
# resolver represents it as a single implicit group covering all the
# lodge's active beds.
#
# The resolver does *not* decide which specific beds of each kind: that
# is the allocator's job (domain §4.6). What it decides is the shape of
# the request — how many beds of which kind are needed — and whether the
# lodge is willing to sell it at all.
class TargetResolver
  # One group of beds the booking needs. For a `bed`-kind booking there
  # is one group per request row; for a whole-lodge booking there is a
  # single group holding every active bed.
  RequestGroup = Struct.new(:bed_kind, :bed_count, :beds, keyword_init: true) do
    # The beds this group covers, or nil for a `bed`-kind group where the
    # beds are chosen by the allocator.
    def whole_lodge?
      !beds.nil?
    end
  end

  # @param booking [Booking] the booking whose request is being resolved
  def initialize(booking)
    @booking = booking
  end

  attr_reader :booking

  # The policy in force for the booking's dates.
  #
  # @return [Policy, nil]
  def policy
    @policy ||= booking.lodge.effective_policy(booking.start_date)
  end

  # Whether the lodge is willing to sell this booking at all.
  #
  # @raise [LodgeNotBookable] when there is no policy in force, or the
  #   policy does not permit this kind of booking
  # @return [Policy]
  def permitted_policy!
    unless booking.lodge.active?
      raise LodgeNotBookable.new(lodge: booking.lodge, booking_kind: booking.booking_kind,
                                 reason: "#{booking.lodge.name} is not currently bookable.")
    end

    current = policy

    if current.nil?
      raise LodgeNotBookable.new(lodge: booking.lodge, booking_kind: booking.booking_kind,
                                 reason: "#{booking.lodge.name} has no bookable policy for those dates.")
    end

    product = booking.product
    if product.nil?
      raise LodgeNotBookable.new(lodge: booking.lodge, booking_kind: booking.booking_kind,
                                 reason: "Unknown booking kind #{booking.booking_kind.inspect}.")
    end

    unless current.allows?(product)
      raise LodgeNotBookable.new(lodge: booking.lodge, booking_kind: booking.booking_kind)
    end

    if product.requires_room
      room = booking.room
      if room.nil? || room.lodge_id != booking.lodge_id
        raise RoomRequired.new(lodge: booking.lodge, room: room)
      end
      unless room.active?
        raise RoomUnavailable.new(room: room, reason: "#{room.name} is not currently bookable.")
      end
    end

    current
  end

  # The groups of beds the booking needs.
  #
  # @raise [EmptyBedRequest] when a bed-kind booking names no beds
  # @return [Array<RequestGroup>]
  def request_groups
    permitted_policy!

    case booking.product&.request_shape
    when :whole_inventory then whole_lodge_groups
    when :bed_mix then bed_request_groups
    when :single_room then []
    else
      raise LodgeNotBookable.new(lodge: booking.lodge, booking_kind: booking.booking_kind,
                                 reason: "Unknown booking kind #{booking.booking_kind.inspect}.")
    end
  end

  # The rooms the booking takes. A room booking names one room; a
  # whole-lodge booking takes every active room; a bed booking takes none.
  def requested_rooms
    permitted_policy!

    case booking.product&.request_shape
    when :single_room then [ booking.room ]
    when :whole_inventory then booking.lodge.active_rooms.order(:id).to_a
    when :bed_mix then []
    else []
    end
  end

  # The beds the booking needs, as the allocator sees them.
  #
  # For a `bed`-kind booking this is the requested mix: one group per
  # `BookingBedRequest` row, naming the kind and the count (domain §3.9a).
  #
  # @return [Array<RequestGroup>]
  def bed_request_groups
    groups = booking.bed_requests.order(:bed_kind).map do |request|
      RequestGroup.new(bed_kind: request.bed_kind, bed_count: request.bed_count)
    end

    raise EmptyBedRequest if groups.empty?

    groups
  end

  # The beds a whole-lodge booking covers: every active bed at the lodge
  # (domain §4.5).
  #
  # @return [Array<RequestGroup>]
  def whole_lodge_groups
    beds = booking.lodge.active_beds.order(:capacity, :id).to_a

    [ RequestGroup.new(bed_kind: nil, bed_count: beds.size, beds: beds) ]
  end
end
