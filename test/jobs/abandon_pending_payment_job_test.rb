require "test_helper"

class AbandonPendingPaymentJobTest < ActiveSupport::TestCase
  test "perform abandons stale holds and returns their ids" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)
    build_bed(lodge: lodge, kind: "bunk")

    start = Time.zone.today + 30
    booking = build_booking(lodge: lodge, booking_kind: "bed", start_date: start, end_date: start + 2)
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)
    BookingSubmitter.new(booking).call
    booking.update!(pending_expires_at: 1.minute.ago)

    ids = AbandonPendingPaymentJob.perform_now

    assert_equal [ booking.id ], ids
    assert_predicate booking.reload, :abandoned?
  end
end
