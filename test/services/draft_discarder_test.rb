require "test_helper"
require "stringio"

class DraftDiscarderTest < ActiveSupport::TestCase
  setup do
    @lodge = build_lodge
  end

  test "deletes a clean draft" do
    booking = draft_booking
    id = booking.id

    discarded = DraftDiscarder.new(booking, actor: :self_service).call

    assert_equal id, discarded
    assert_nil Booking.find_by(id: id)
  end

  test "deletes the draft's bed request rows" do
    booking = draft_booking
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    DraftDiscarder.new(booking, actor: :self_service).call

    assert_equal 0, BookingBedRequest.where(booking_id: booking.id).count
  end

  test "writes no events, cancellation, or payment" do
    booking = draft_booking

    assert_no_difference [ -> { BookingEvent.count }, -> { BookingCancellation.count },
                           -> { Payment.count }, -> { BedAssignment.count } ] do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "logs one structured discard line" do
    booking = draft_booking

    log = capture_logs { DraftDiscarder.new(booking, actor: :self_service).call }

    assert_match(/draft_discarded booking_id=#{booking.id}/, log)
    assert_match(/lodge_id=#{@lodge.id}/, log)
    assert_match(/actor=self_service/, log)
  end

  test "the log line carries no PII" do
    booking = draft_booking(contact_name: "Alice Example", contact_email: "alice@example.com",
                            contact_phone: "021 555 0123", special_notes: "Quiet please")

    log = capture_logs { DraftDiscarder.new(booking, actor: :self_service).call }

    refute_includes log, "Alice"
    refute_includes log, "alice@example.com"
    refute_includes log, "021 555 0123"
    refute_includes log, "Quiet please"
  end

  test "an admin discard logs the admin id" do
    admin = build_admin_user
    booking = draft_booking

    log = capture_logs { DraftDiscarder.new(booking, actor: admin).call }

    assert_match(/actor=admin admin_id=#{admin.id}/, log)
  end

  test "refuses a booking that is no longer draft" do
    booking = build_booking(lodge: @lodge, status: :pending_payment)

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
    assert_predicate booking.reload, :pending_payment?
  end

  test "refuses a draft with an audit event" do
    booking = draft_booking
    booking.record_event(:status_changed)

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
    assert Booking.exists?(booking.id)
  end

  test "refuses a priced draft" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)
    booking = build_priced_booking(lodge: lodge, beds: [ build_bed(lodge: lodge) ])

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "refuses a draft carrying a price snapshot even without an event" do
    booking = draft_booking
    # `update_columns` bypasses the audit callback, isolating the snapshot
    # guard from the event guard.
    booking.update_columns(pricing_snapshot: pricing_snapshot_payload)

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "refuses a draft with bed assignments" do
    booking = draft_booking
    bed = build_bed(lodge: @lodge)
    booking.bed_assignments.create!(bed: bed, night_date: booking.start_date)

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "refuses a draft with a payment" do
    booking = draft_booking
    build_charge(booking: booking, amount: BigDecimal("10.00"))

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "refuses a draft with a cancellation record" do
    booking = draft_booking
    BookingCancellation.create!(
      booking: booking, reason: :guest_requested, cancelled_by_kind: :self_service,
      cancelled_at: Time.current, policy_snapshot: policy_snapshot_payload,
      actual_refund_pct: 0, actual_refund_amount: 0
    )

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking, actor: :self_service).call
    end
  end

  test "a discard followed by a submit is refused as not submittable" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    booking = build_booking(lodge: lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)

    DraftDiscarder.new(booking, actor: :self_service).call

    assert_raises(BookingNotSubmittable) do
      BookingSubmitter.new(booking).call
    end
  end

  test "a submit followed by a discard is refused as not a draft" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")
    booking = build_booking(lodge: lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(booking).call

    assert_raises(DraftNotDiscardable) do
      DraftDiscarder.new(booking.reload, actor: :self_service).call
    end
    assert_predicate booking.reload, :pending_payment?
  end

  private

  def draft_booking(**attributes)
    start = Time.zone.today + 30
    build_booking(
      lodge: @lodge, start_date: start, end_date: start + 2, **attributes
    )
  end

  def capture_logs
    io = StringIO.new
    previous = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = previous
  end
end
