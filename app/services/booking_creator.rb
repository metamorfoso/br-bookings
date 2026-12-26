# Turns a validated booking intake into a persisted draft booking and its
# bed request rows (domain §3.9, §3.9a, §4.5, §11.19).
#
# Creation is deliberately separate from submission (decision D1 in
# architecture/08-booking-creation-plan.md). This service writes the shape
# of the request; `BookingSubmitter` later allocates the beds, prices the
# stay and starts the hold. A failed submit leaves a draft the caller can
# correct or discard.
#
# The service does not check availability or price (decision D10): both are
# stale by submit and are checked authoritatively under the lodge lock. The
# only gate here is the policy gate, because it depends solely on the
# lodge, the kind and the start date.
#
# ## Written attributes
#
# `price_basis` is mapped explicitly (decision D2), `requires_admin_approval`
# is recorded from the kind (decision D6), and the confirmation token is
# minted at creation (decision D7). No audit event is written: the trail
# starts when the booking is submitted (decision D8).
class BookingCreator
  # The persisted booking and the one copy of its raw confirmation token.
  #
  # The token is returned so the caller can send the link; it is never
  # stored, logged or audited. A later re-send uses
  # `Booking#rotate_confirmation_token!`.
  Result = Struct.new(:booking, :raw_token, keyword_init: true)

  # The v1 price basis for each booking kind (decision D2). `price_basis` is
  # not derived from `booking_kind` in the domain; this mapping is the one
  # place that decides the v1 equivalence.
  PRICE_BASES = {
    "bed" => "bed",
    "room" => "room",
    "lodge" => "lodge"
  }.freeze

  # A reference collision is a race between two uncommitted bookings. The
  # unique index is authoritative; this gives the losing insert a bounded
  # number of fresh references before surfacing the error.
  REFERENCE_ATTEMPTS = 3
  REFERENCE_INDEX = "index_bookings_on_reference"

  # @param lodge [Lodge] the lodge the booking is for
  # @param booking_kind [String] "bed" or "lodge"
  # @param start_date [Date] check-in date
  # @param end_date [Date] check-out date (exclusive)
  # @param contact_name [String] the booker's name
  # @param contact_email [String] the booker's email
  # @param contact_phone [String] the booker's phone
  # @param requests [Hash, Array, nil] `{kind => count}` or `[ [kind, count], ... ]`
  # @param accommodation_type [AccommodationType, nil] an optional offered type
  # @param is_member_booking [Boolean] whether the booker is a member
  # @param credit_claims [Array<Hash>, nil] work-party claims, each
  #   `{credits:, bed_count:}`. Empty or nil means no credits were claimed.
  # @param special_notes [String, nil] free-text notes
  def initialize(lodge:, booking_kind:, start_date:, end_date:,
                 contact_name:, contact_email:, contact_phone:,
                 requests: nil, room: nil, accommodation_type: nil, is_member_booking: false,
                 credit_claims: nil, special_notes: nil)
    @lodge = lodge
    @booking_kind = booking_kind
    @start_date = start_date
    @end_date = end_date
    @contact_name = contact_name
    @contact_email = contact_email
    @contact_phone = contact_phone
    @requests = requests
    @room = room
    @accommodation_type = accommodation_type
    @is_member_booking = is_member_booking
    @credit_claims = credit_claims
    @special_notes = special_notes
  end

  attr_reader :lodge, :booking_kind, :start_date, :end_date,
              :contact_name, :contact_email, :contact_phone, :requests, :room,
              :accommodation_type, :is_member_booking,
              :credit_claims, :special_notes

  # The memoised, unsaved booking with its derived attributes and built
  # request rows. The public form uses this to render validation errors
  # without writing.
  #
  # @return [Booking]
  def build
    @booking ||= begin
      @raw_token = SecureRandom.urlsafe_base64(24)
      guard_accommodation_type!
      booking = Booking.new(base_attributes)
      assign_request_rows(booking)
      assign_credit_claims(booking)
      booking
    end
  end

  # The memoised booking.
  #
  # @return [Booking]
  def booking
    build
  end

  # Builds, validates, checks the policy and persists the draft.
  #
  # @raise [ActiveRecord::RecordInvalid] when the booking fails a model validation
  # @raise [LodgeNotBookable] when the lodge's policy refuses the booking
  # @return [Result]
  def call
    build
    raise ActiveRecord::RecordInvalid.new(booking) unless booking.valid?

    TargetResolver.new(booking).permitted_policy!
    save_with_reference_retry!

    Result.new(booking: booking, raw_token: @raw_token)
  end

  private

  # Saves the booking, retrying only when the inserted reference collided
  # with another booking. The savepoint keeps a retry safe even when the
  # creator is called inside an outer transaction.
  def save_with_reference_retry!
    attempts = 0

    begin
      Booking.transaction(requires_new: true) { booking.save! }
    rescue ActiveRecord::RecordNotUnique => e
      raise unless reference_collision?(e)
      raise if (attempts += 1) >= REFERENCE_ATTEMPTS

      booking.reference = nil
      retry
    end
  end

  def reference_collision?(error)
    error.message.include?(REFERENCE_INDEX)
  end

  def base_attributes
    product = BookingProduct.for(booking_kind)

    {
      lodge: lodge,
      booking_kind: booking_kind,
      price_basis: PRICE_BASES[booking_kind],
      room: product&.requires_room ? room : nil,
      confirmation_token_hash: Booking.token_hash(@raw_token),
      confirmation_token_rotated_at: nil,
      start_date: start_date,
      end_date: end_date,
      contact_name: contact_name,
      contact_email: contact_email,
      contact_phone: contact_phone,
      accommodation_type: accommodation_type,
      is_member_booking: is_member_booking,
      special_notes: special_notes,
      currency: Booking::CURRENCY,
      requires_admin_approval: product&.needs_approval || false
    }
  end

  # Adds the request shape for the booking's kind. An unknown kind adds
  # nothing and is left to the model's inclusion validation, so it fails as
  # a `RecordInvalid` rather than a `KeyError` (decision D2).
  def assign_request_rows(booking)
    product = BookingProduct.for(booking.booking_kind)
    return if product.nil?

    case product.request_shape
    when :bed_mix
      if room.present?
        raise RoomRequiresRoomBooking.new(lodge: lodge, booking_kind: booking.booking_kind)
      end

      counts = normalized_requests
      raise EmptyBedRequest if counts.empty?

      booking.bed_count = counts.values.sum
      counts.each do |kind, count|
        booking.bed_requests.build(bed_kind: kind, bed_count: count)
      end
    when :single_room
      if requests.present?
        raise RoomBookingTakesNoBedRequest.new(lodge: lodge, booking_kind: booking.booking_kind)
      end
      raise RoomRequired.new(lodge: lodge) if room.blank?
      raise RoomRequired.new(lodge: lodge, room: room) unless room.lodge_id == lodge.id

      booking.bed_count = 0
    when :whole_inventory
      if room.present?
        raise RoomRequiresRoomBooking.new(lodge: lodge, booking_kind: booking.booking_kind)
      end
      if requests.present?
        raise LodgeBookingTakesNoRequest.new(lodge: lodge, booking_kind: booking.booking_kind)
      end

      active_beds = lodge.active_beds.count
      active_rooms = lodge.active_rooms.count
      raise NoActiveBeds.new(lodge: lodge) if active_beds.zero? && active_rooms.zero?

      booking.bed_count = active_beds
    end
  end

  # Builds the credit claims as unsaved children so the form's read-only
  # quote can price them before anything is persisted. Guests claim
  # nothing; the form already filters them out.
  def assign_credit_claims(booking)
    Array(credit_claims).each do |claim|
      booking.credit_claims.build(
        credits: claim[:credits] || claim["credits"],
        bed_count: claim[:bed_count] || claim["bed_count"]
      )
    end
  end

  # Normalises the intake into one count per kind, summing repeated lines
  # (decision D4).
  #
  # @return [Hash{String => Integer}]
  def normalized_requests
    pairs =
      case requests
      when nil then []
      when Hash then requests.to_a
      when Array then requests
      else raise InvalidBedRequest.new(count: requests)
      end

    pairs.each_with_object(Hash.new(0)) do |(kind, count), counts|
      kind = kind.to_s
      raise InvalidBedRequest.new(bed_kind: kind, count: count) unless Bed::KINDS.include?(kind)

      counts[kind] += normalized_count(kind, count)
    end
  end

  # Accepts a positive Integer, or a string of digits with no leading zero.
  # Everything else is refused rather than coerced (decision D4).
  def normalized_count(kind, value)
    count =
      case value
      when Integer then value
      when String then value.match?(/\A[1-9]\d*\z/) ? value.to_i : nil
      end

    raise InvalidBedRequest.new(bed_kind: kind, count: value) if count.nil? || count <= 0

    count
  end

  # The type, when supplied, must be one the lodge offers (decision D9).
  def guard_accommodation_type!
    return if accommodation_type.blank?
    return if lodge.lodge_accommodation_types.exists?(accommodation_type_id: accommodation_type.id)

    raise AccommodationTypeNotOffered.new(lodge: lodge, accommodation_type: accommodation_type)
  end
end
