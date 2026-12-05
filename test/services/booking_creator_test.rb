require "test_helper"

class BookingCreatorTest < ActiveSupport::TestCase
  setup do
    @lodge = build_bookable_lodge
  end

  # --- Creation ----------------------------------------------------------

  test "a bed booking writes a draft with one row per kind" do
    result = create_booking(requests: { "double" => 1, "bunk" => 2 })
    booking = result.booking

    assert_predicate booking, :persisted?
    assert_predicate booking, :draft?
    assert_equal "bed", booking.price_basis
    refute booking.requires_admin_approval
    assert_equal 3, booking.bed_count

    rows = booking.bed_requests.order(:bed_kind).pluck(:bed_kind, :bed_count).to_h
    assert_equal({ "bunk" => 2, "double" => 1 }, rows)
  end

  test "a whole-lodge booking covers every active bed and has no request rows" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    build_bed(lodge: lodge, kind: "bunk", active: false)

    result = BookingCreator.new(
      **build_creator_intake(lodge: lodge, booking_kind: "lodge", requests: nil)
    ).call
    booking = result.booking

    assert_equal "lodge", booking.price_basis
    assert booking.requires_admin_approval
    assert_equal 2, booking.bed_count
    assert_empty booking.bed_requests.reload
  end

  test "a reference collision is retried with a fresh reference" do
    used = "BR-AAAAAA"
    build_booking(lodge: @lodge, reference: used)

    creator = BookingCreator.new(**build_creator_intake(lodge: @lodge))
    booking = creator.booking
    booking.reference = used

    result = creator.call

    assert_predicate result.booking, :persisted?
    refute_equal used, result.booking.reference
    assert_match BookingReference::PATTERN, result.booking.reference
  end

  test "a persistent reference collision raises after the retry limit" do
    creator = BookingCreator.new(**build_creator_intake(lodge: @lodge))
    booking = creator.booking
    attempts = 0

    booking.define_singleton_method(:save!) do
      attempts += 1
      raise ActiveRecord::RecordNotUnique,
            'duplicate key value violates unique constraint "index_bookings_on_reference"'
    end

    assert_raises(ActiveRecord::RecordNotUnique) { creator.call }
    assert_equal BookingCreator::REFERENCE_ATTEMPTS, attempts
  end

  test "the stored token hash matches the returned raw token" do
    result = create_booking

    assert_equal Booking.token_hash(result.raw_token), result.booking.confirmation_token_hash
    assert_equal result.booking, Booking.find_by_confirmation_token(result.raw_token)
    assert_nil result.booking.confirmation_token_rotated_at
  end

  test "the raw token is written nowhere in the row and nothing is audited" do
    result = create_booking
    raw = result.raw_token

    refute result.booking.attributes.values.any? { |value| value.to_s.include?(raw) }
    assert_empty result.booking.booking_events.reload
  end

  test "creation writes no audit event" do
    result = create_booking

    assert_empty result.booking.booking_events.reload
  end

  test "the contact email is normalised" do
    result = create_booking(contact_email: "  Alice@Example.COM  ")

    assert_equal "alice@example.com", result.booking.contact_email
  end

  test "an accommodation type offered by the lodge is persisted" do
    type = build_accommodation_type(code: "catered")
    LodgeAccommodationType.create!(lodge: @lodge, accommodation_type: type)

    booking = create_booking(accommodation_type: type).booking

    assert_equal type.id, booking.accommodation_type_id
  end

  # --- Normalisation -----------------------------------------------------

  test "duplicate kinds are summed into one row" do
    booking = create_booking(requests: [ [ "bunk", 1 ], [ "double", 1 ], [ "bunk", 2 ] ]).booking

    assert_equal 3, booking.bed_requests.find_by(bed_kind: "bunk").bed_count
    assert_equal 1, booking.bed_requests.find_by(bed_kind: "double").bed_count
    assert_equal 4, booking.bed_count
  end

  test "string keys and digit-string counts are accepted" do
    booking = create_booking(requests: { bunk: "2", double: 1 }).booking

    assert_equal 2, booking.bed_requests.find_by(bed_kind: "bunk").bed_count
    assert_equal 1, booking.bed_requests.find_by(bed_kind: "double").bed_count
    assert_equal 3, booking.bed_count
  end

  test "zero, negative, non-integer and unknown kinds raise and write nothing" do
    [ { "bunk" => 0 }, { "bunk" => -1 }, { "bunk" => 2.5 },
      { "bunk" => "2.5" }, { "tent" => 1 } ].each do |requests|
      assert_no_difference -> { Booking.count } do
        assert_raises(InvalidBedRequest) { create_booking(requests: requests) }
      end
    end
  end

  test "a digit string is parsed while a decimal string is refused" do
    booking = create_booking(requests: { "bunk" => "2" }).booking
    assert_equal 2, booking.bed_count

    assert_raises(InvalidBedRequest) do
      create_booking(requests: { "bunk" => "2.5" })
    end
  end

  test "an empty bed mix raises EmptyBedRequest and writes nothing" do
    [ {}, [], nil ].each do |requests|
      assert_no_difference -> { Booking.count } do
        assert_raises(EmptyBedRequest) { create_booking(requests: requests) }
      end
    end
  end

  test "a whole-lodge booking with requests is refused" do
    lodge = build_bookable_lodge(allows_whole_target: true)

    assert_no_difference -> { Booking.count } do
      assert_raises(LodgeBookingTakesNoRequest) do
        BookingCreator.new(
          **build_creator_intake(lodge: lodge, booking_kind: "lodge", requests: { "bunk" => 1 })
        ).call
      end
    end
  end

  # --- Guards ------------------------------------------------------------

  test "an inactive lodge is refused" do
    lodge = build_bookable_lodge(active: false)

    assert_no_difference -> { Booking.count } do
      assert_raises(LodgeNotBookable) do
        BookingCreator.new(**build_creator_intake(lodge: lodge)).call
      end
    end
  end

  test "a lodge with no policy is refused" do
    lodge = build_lodge

    assert_no_difference -> { Booking.count } do
      assert_raises(LodgeNotBookable) do
        BookingCreator.new(**build_creator_intake(lodge: lodge)).call
      end
    end
  end

  test "a policy that refuses the kind is refused" do
    lodge = build_lodge
    build_policy(lodge: lodge, allows_bed_target: false)

    assert_no_difference -> { Booking.count } do
      assert_raises(LodgeNotBookable) do
        BookingCreator.new(**build_creator_intake(lodge: lodge)).call
      end
    end
  end

  test "an accommodation type the lodge does not offer is refused" do
    type = build_accommodation_type(code: "self_catered")

    assert_no_difference -> { Booking.count } do
      assert_raises(AccommodationTypeNotOffered) do
        create_booking(accommodation_type: type)
      end
    end
  end

  test "a whole-lodge booking at a lodge with no active beds is refused" do
    lodge = build_bookable_lodge(allows_whole_target: true)

    assert_no_difference -> { Booking.count } do
      assert_raises(NoActiveBeds) do
        BookingCreator.new(
          **build_creator_intake(lodge: lodge, booking_kind: "lodge", requests: nil)
        ).call
      end
    end
  end

  test "a blank contact email raises RecordInvalid and writes nothing" do
    assert_no_difference -> { Booking.count } do
      assert_raises(ActiveRecord::RecordInvalid) do
        create_booking(contact_email: "   ")
      end
    end
  end

  test "reversed dates raise RecordInvalid and write nothing" do
    start = Time.zone.today + 30

    assert_no_difference -> { Booking.count } do
      assert_raises(ActiveRecord::RecordInvalid) do
        create_booking(start_date: start, end_date: start)
      end
    end
  end

  # --- Integration with the existing submit path -------------------------

  test "creator then submitter holds the requested mix and prices it" do
    build_pricing_table(lodge: @lodge)
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "double")

    result = create_booking(requests: { "bunk" => 1, "double" => 1 })
    booking = BookingSubmitter.new(result.booking).call

    assert_predicate booking, :pending_payment?
    assert_equal %w[bunk double], booking.beds.distinct.map(&:kind).sort
    assert_equal booking.bed_count, booking.bed_requests.sum(:bed_count)
    assert booking.priced?
    assert_not_nil booking.pending_expires_at
    assert_operator booking.pending_expires_at, :>, Time.current
    assert_operator booking.pending_expires_at, :<=, Time.current + 33.minutes
    assert booking.booking_events.exists?(event_type: :requested)
  end

  test "creator then submitter routes a whole-lodge booking through approval and starts the hold" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")

    result = BookingCreator.new(
      **build_creator_intake(lodge: lodge, booking_kind: "lodge", requests: nil)
    ).call
    booking = BookingSubmitter.new(result.booking).call

    assert_predicate booking, :pending_admin_approval?
    assert_nil booking.pending_expires_at

    before = Time.current
    booking.approve!

    assert_predicate booking, :pending_payment?
    assert_not_nil booking.pending_expires_at
    assert_operator booking.pending_expires_at, :>=, before + 24.hours
    assert_operator booking.pending_expires_at, :<=, Time.current + 24.hours
  end

  test "creator then DraftDiscarder removes the draft" do
    result = create_booking
    id = result.booking.id

    DraftDiscarder.new(result.booking, actor: :self_service).call

    assert_nil Booking.find_by(id: id)
  end

  private

  def create_booking(**overrides)
    BookingCreator.new(**build_creator_intake(lodge: @lodge, **overrides)).call
  end
end
