require "test_helper"

class Public::BookingFormTest < ActiveSupport::TestCase
  START = Time.zone.today + 30

  setup do
    @lodge = build_bookable_lodge
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  # --- Request shaping ---------------------------------------------------

  test "bed requests are normalized and zeros dropped" do
    form = build_form(bed_counts: { "bunk" => "1", "double" => "0", "queen" => "" })

    review = form.review

    assert_not_nil review
    assert_equal({ "bunk" => "1" }, form.requests)
    assert_equal 1, review.booking.bed_requests.size
  end

  test "a whole-lodge booking drops request params" do
    lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: lodge, kind: "bunk")
    build_bed(lodge: lodge, kind: "double")
    build_pricing_table(lodge: lodge)

    form = build_form(lodge: lodge, booking_kind: "lodge", bed_counts: { "bunk" => "1" })

    review = form.review

    assert_not_nil review
    assert_nil form.requests
    assert_empty review.booking.bed_requests
  end

  test "party size is not part of the booking" do
    review = build_form(party_size: "99").review

    assert_not_nil review
    refute_respond_to review.booking, :party_size
  end

  test "a guest's credits are dropped" do
    form = build_form(member_verified: false, member_work_party_code: "RM60")

    review = form.review

    refute review.booking.is_member_booking?
    assert_empty review.booking.credit_claims
  end

  test "member status comes from the session, never a form param" do
    form = build_form(member_verified: true, is_member_booking: "false",
                      member_work_party_code: "RM60")

    review = form.review

    assert review.booking.is_member_booking?
    assert_equal [ 6 ], review.booking.credit_claims.map(&:credits)
    assert_equal [ 2 ], review.booking.credit_claims.map(&:bed_count)
  end

  test "a tier code is stored as that tier's minimum credits" do
    form = build_form(member_verified: true, member_work_party_code: "RM50")

    review = form.review

    assert_equal [ 4 ], review.booking.credit_claims.map(&:credits)
  end

  test "a blank code claims the zero-credit member tier for every bed" do
    form = build_form(member_verified: true, member_work_party_code: "")

    review = form.review

    assert review.booking.is_member_booking?
    claims = review.booking.credit_claims
    assert_equal [ 0 ], claims.map(&:credits)
    assert_equal [ 2 ], claims.map(&:bed_count)
  end

  test "per-bunk codes aggregate into one claim per tier" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "RM60" }
    )

    review = form.review

    assert_equal 1, review.booking.credit_claims.size
    assert_equal 6, review.booking.credit_claims.first.credits
    assert_equal 2, review.booking.credit_claims.first.bed_count
  end

  test "per-bunk codes keep different tiers apart" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "RM30" }
    )

    review = form.review

    claims = review.booking.credit_claims
    assert_equal [ 6, 1 ], claims.map(&:credits)
    assert_equal [ 1, 1 ], claims.map(&:bed_count)
  end

  test "a per-bunk split missing a bed is refused" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "RM60" }
    )

    assert_nil form.review

    assert_equal :invalid, form.outcome
    assert_includes form.errors, "Choose a work-party code for every bed, or use one code for all of them."
  end

  test "a blank per-bunk code means no credits for that bed" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "" }
    )

    review = form.review

    claims = review.booking.credit_claims
    assert_equal [ 6, 0 ], claims.map(&:credits)
    assert_equal [ 1, 1 ], claims.map(&:bed_count)
  end

  test "all blank per-bunk codes aggregate into one zero-credit claim" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "", "double-0" => "" }
    )

    review = form.review

    claims = review.booking.credit_claims
    assert_equal [ 0 ], claims.map(&:credits)
    assert_equal [ 2 ], claims.map(&:bed_count)
  end

  test "a member bed with no work party credits is priced and submitted" do
    start = (Time.zone.today + 30).next_occurring(:friday)
    params = {
      member_verified: true,
      start_date: start.iso8601,
      end_date: (start + 2).iso8601,
      per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "" }
    }

    review = build_form(**params).review
    assert_not_nil review
    assert_equal BigDecimal("255.00"), review.quote.total

    result = build_form(quoted_total: "255.00", **params).submit
    assert_not_nil result
    assert_equal BigDecimal("255.00"), result.booking.total
    assert_equal result.booking.total,
                 result.booking.line_items.sum(BigDecimal("0"), &:amount)
  end

  test "an unknown per-bunk code is refused" do
    form = build_form(
      member_verified: true,
      per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "NOPE" }
    )

    assert_nil form.review
    assert_includes form.errors, "That work party code is not recognised."
  end

  test "an unknown work party code is refused" do
    form = build_form(member_verified: true, member_work_party_code: "NOPE")

    assert_nil form.review

    assert_equal :invalid, form.outcome
    assert_includes form.errors, "That work party code is not recognised."
  end

  test "the offered codes exclude the zero-credit tiers" do
    codes = build_form(member_verified: true).member_tier_options.map(&:last)

    assert_includes codes, "RM60"
    refute_includes codes, "non_member"
    refute_includes codes, "member_zero"
  end

  test "an active offered accommodation type is accepted" do
    type = build_accommodation_type(code: "catered")
    LodgeAccommodationType.create!(lodge: @lodge, accommodation_type: type, active: true)

    form = build_form(accommodation_type_id: type.id)
    review = form.review

    assert_not_nil review
    assert_equal type.id, review.booking.accommodation_type_id
  end

  test "an unoffered accommodation type populates a form error" do
    type = build_accommodation_type(code: "catered")
    form = build_form(accommodation_type_id: type.id)

    assert_nil form.review
    assert_includes form.errors, "That accommodation type is not offered by this lodge."
  end

  # --- Review ------------------------------------------------------------

  test "review writes nothing and ignores blank contact details" do
    form = build_form(contact_name: "", contact_email: "", contact_phone: "")

    assert_no_difference -> { Booking.count } do
      assert_not_nil form.review
    end
  end

  test "review rejects invalid dates, kind, and an empty bed mix" do
    past = build_form(start_date: (Time.zone.today - 1).iso8601)
    reversed = build_form(end_date: START.iso8601)
    too_long = build_form(end_date: (START + 61).iso8601)
    bad_kind = build_form(booking_kind: "tent")
    no_beds = build_form(bed_counts: {})

    [ past, reversed, too_long, bad_kind, no_beds ].each do |form|
      assert_nil form.review
      assert form.errors.any?, "expected errors for #{form.params.inspect}"
    end
  end

  test "review quotes the requested mix without allocating" do
    form = build_form

    assert_no_difference -> { BedAssignment.count } do
      review = form.review
      assert_not_nil review
      assert_equal 2, review.booking.bed_count
      assert_operator review.quote.total, :>, 0
    end
  end

  test "review surfaces a claim coverage error instead of quoting" do
    partial = build_booking_record(
      lodge: @lodge,
      start_date: START,
      end_date: START + 2,
      bed_count: 2,
      is_member_booking: true,
      credit_claims: [ { credits: 6, bed_count: 1 } ]
    )
    creator = Object.new
    creator.define_singleton_method(:build) { partial }

    form = build_form(member_verified: true)
    form.define_singleton_method(:creator) { creator }

    assert_nil form.review
    assert_nil form.quote
    assert_equal :invalid, form.outcome
    assert_includes form.errors, "Credit claims must cover every bed in the booking"
  end

  # --- Submit ------------------------------------------------------------

  test "a successful submit returns a pending booking whose token resolves" do
    form = build_form
    total = form.review.quote.total
    submitting = build_form(quoted_total: total.to_s)

    result = submitting.submit

    assert_not_nil result
    assert_predicate result.booking, :pending_payment?
    assert_equal result.booking, Booking.find_by_confirmation_token(result.raw_token)
  end

  test "a model validation failure populates errors and writes nothing" do
    form = build_form(contact_name: "")

    assert_no_difference -> { Booking.count } do
      assert_nil form.submit
    end

    assert form.errors.any?
  end

  test "an unavailable mix discards the clean draft" do
    held = build_booking(lodge: @lodge, start_date: START, end_date: START + 2)
    build_booking_bed_request(booking: held, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(held).call

    form = build_form(bed_counts: { "bunk" => "1" })

    assert_no_difference -> { Booking.count } do
      assert_nil form.submit
    end

    assert_equal :unavailable, form.outcome
  end

  test "a stale quoted_total discards the draft and exposes the new quote" do
    form = build_form(quoted_total: "1.00")

    assert_no_difference -> { Booking.count } do
      assert_nil form.submit
    end

    assert_equal :price_changed, form.outcome
    assert_not_nil form.quote
    assert_match(/price changed/i, form.message)
  end

  private

  def build_form(lodge: @lodge, member_verified: false, **overrides)
    params = {
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: "bed",
      bed_counts: { "bunk" => "1", "double" => "1" },
      contact_name: "Form Booker",
      contact_email: "form@example.com",
      contact_phone: "021 555 0199"
    }.merge(overrides)

    Public::BookingForm.new(
      lodge: lodge,
      member_verified: member_verified,
      params: params.compact
    )
  end
end
