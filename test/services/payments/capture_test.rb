require "test_helper"

class PaymentsStubProcessorTest < ActiveSupport::TestCase
  test "always returns a succeeded stub result with no I/O" do
    booking = build_submitted_booking

    result = Payments::StubProcessor.new.call(booking)

    assert_predicate result, :succeeded?
    assert_equal :succeeded, result.status
    assert_equal :stub, result.processor
    assert_equal "stub:#{booking.id}", result.external_id
    assert_equal "auto-approved (stub)", result.stub_reason
    assert_equal({ "stub" => true, "reason" => "auto-approved (stub)" }, result.raw_response)
  end
end

class PaymentsCaptureTest < ActiveSupport::TestCase
  setup do
    @lodge = build_lodge
    @total = BigDecimal("123.45")
  end

  test "writes one succeeded charge, charges the total, and confirms" do
    booking = pending_booking

    payment = Payments::Capture.new(booking).call

    assert_equal 1, booking.payments.charges.succeeded.count
    assert_equal @total, payment.amount
    assert_equal "NZD", payment.currency
    assert_equal "stub:#{booking.id}", payment.external_id
    assert_equal "auto-approved (stub)", payment.stub_reason
    assert_predicate payment, :kind_charge?
    assert_predicate payment, :status_succeeded?
    assert_predicate payment, :processor_stub?
    assert_not_nil payment.processed_at
    assert_predicate booking.reload, :confirmed?
    assert_equal payment, booking.succeeded_charge
  end

  test "records payment_succeeded before confirmed" do
    booking = pending_booking

    payment = Payments::Capture.new(booking).call

    events = booking.booking_events.reload.ordered.to_a
    assert_equal %w[payment_succeeded confirmed], events.map(&:event_type)
    payment_event = events.first
    assert_equal payment.id, payment_event.diff_snapshot["payment_id"]["new"]
    assert_equal "123.45", payment_event.diff_snapshot["amount"]["new"]
    assert_equal "stub:#{booking.id}", payment_event.diff_snapshot["external_id"]["new"]
  end

  test "is idempotent and adds no events on a second call" do
    booking = pending_booking

    first = Payments::Capture.new(booking).call
    events_after_first = booking.booking_events.reload.count

    second = nil
    assert_no_difference -> { Payment.count } do
      assert_no_difference -> { BookingEvent.count } do
        second = Payments::Capture.new(booking).call
      end
    end

    assert_equal first.id, second.id
    assert_equal events_after_first, booking.booking_events.reload.count
    assert_equal 1, booking.payments.charges.succeeded.count
  end

  test "refuses a draft" do
    booking = build_submitted_booking(lodge: @lodge, status: :draft, total: @total)

    assert_raises(Payments::NotPayable) { Payments::Capture.new(booking).call }
    assert_equal 0, booking.payments.count
    assert_predicate booking.reload, :draft?
  end

  test "refuses a booking awaiting admin approval" do
    booking = build_submitted_booking(lodge: @lodge, status: :pending_admin_approval, total: @total)

    assert_raises(Payments::NotPayable) { Payments::Capture.new(booking).call }
    assert_equal 0, booking.payments.count
    assert_predicate booking.reload, :pending_admin_approval?
  end

  test "refuses a confirmed booking that has no charge" do
    booking = build_submitted_booking(lodge: @lodge, status: :confirmed, total: @total)

    assert_raises(Payments::NotPayable) { Payments::Capture.new(booking).call }
    assert_equal 0, booking.payments.count
  end

  test "refuses cancelled, abandoned and completed bookings" do
    %i[cancelled abandoned completed].each do |status|
      booking = build_submitted_booking(lodge: @lodge, status: status, total: @total)

      assert_raises(Payments::NotPayable, "expected #{status} to be refused") do
        Payments::Capture.new(booking).call
      end
      assert_equal 0, booking.payments.count
    end
  end

  test "refuses an expired hold and writes nothing" do
    booking = pending_booking(pending_expires_at: 1.minute.ago)

    assert_no_difference -> { Payment.count } do
      assert_no_difference -> { BookingEvent.count } do
        assert_raises(Payments::HoldExpired) { Payments::Capture.new(booking).call }
      end
    end

    assert_predicate booking.reload, :pending_payment?
    assert_equal 0, booking.bed_assignments.count
  end

  test "refuses a non-positive total" do
    booking = pending_booking(total: BigDecimal("0.00"))

    assert_raises(Payments::InvalidAmount) { Payments::Capture.new(booking).call }
    assert_equal 0, booking.payments.count
    assert_predicate booking.reload, :pending_payment?
  end

  test "attributes a public stub to the booking's own actor" do
    booking = pending_booking

    Payments::Capture.new(booking).call

    event = booking.booking_events.reload.of_type(:payment_succeeded).first
    assert_equal "guest", event.actor_kind
    assert_equal booking.contact_email, event.actor_identifier
  end

  test "attributes an admin capture to the admin" do
    booking = pending_booking
    admin = build_admin_user

    Payments::Capture.new(booking, actor: admin).call

    event = booking.booking_events.reload.of_type(:payment_succeeded).first
    assert_equal "admin", event.actor_kind
    assert_equal admin.id, event.actor_identifier.to_s
    confirmed = booking.booking_events.reload.of_type(:confirmed).first
    assert_equal "admin", confirmed.actor_kind
    assert_equal admin.id, confirmed.actor_identifier.to_s
  end

  test "returns the existing charge even if the booking is already confirmed" do
    booking = build_submitted_booking(lodge: @lodge, status: :confirmed, total: @total)
    charge = build_charge(booking: booking, amount: @total)

    returned = Payments::Capture.new(booking).call

    assert_equal charge.id, returned.id
    assert_equal 1, booking.payments.charges.succeeded.count
  end

  private

  def pending_booking(**attributes)
    build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: @total,
      pending_expires_at: 1.hour.from_now,
      **attributes
    )
  end
end

# The lock is what stops the hold sweep and a payment from both winning. The
# capture threads run on separate connections, so this class is deliberately
# not transactional and cleans up by hand.
class PaymentsCaptureConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @lodge = build_lodge
    @booking = held_booking
  end

  teardown do
    next if @booking.nil?

    ActiveRecord::Base.connection.execute("TRUNCATE TABLE booking_events")

    Payment.where(booking_id: @booking.id).delete_all
    BedAssignment.where(booking_id: @booking.id).delete_all
    LineItem.where(booking_id: @booking.id).delete_all
    BookingBedRequest.where(booking_id: @booking.id).delete_all
    Booking.where(id: @booking.id).delete_all
    @lodge.delete
  end

  test "waits for the booking row lock before writing the charge" do
    lock_held = Queue.new
    release_lock = Queue.new
    capture_result = Queue.new

    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Booking.find(@booking.id).with_lock do
          lock_held << true
          release_lock.pop
        end
      end
    end

    lock_held.pop(timeout: 10) || flunk("the lock holder did not acquire the booking lock")

    capturer = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        capture_result << Payments::Capture.new(Booking.find(@booking.id)).call
      rescue StandardError => error
        capture_result << error
      end
    end

    assert_nil capture_result.pop(timeout: 1),
               "the capture should block on the row lock rather than write a charge"
    assert_equal 0, Payment.where(booking_id: @booking.id).count

    release_lock << true
    assert holder.join(10), "the lock holder did not finish"

    payment = capture_result.pop(timeout: 10)
    assert_kind_of Payment, payment
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :confirmed?
  ensure
    release_lock << true
    [ holder, capturer ].compact.each do |thread|
      thread.kill
      thread.join
    end
  end

  test "the sweep wins and the payment is refused with no charge" do
    @booking.update!(pending_expires_at: 1.minute.ago)
    AbandonStaleHolds.new(now: Time.current).call

    assert_raises(Payments::NotPayable) do
      Payments::Capture.new(Booking.find(@booking.id)).call
    end
    assert_equal 0, Payment.where(booking_id: @booking.id).count
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :abandoned?
  end

  test "the payment wins and the sweep skips the confirmed booking" do
    Payments::Capture.new(Booking.find(@booking.id)).call

    ids = AbandonStaleHolds.new(now: @booking.pending_expires_at + 1.minute).call

    assert_empty ids
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :confirmed?
    assert_equal 1, Payment.where(booking_id: @booking.id, kind: :charge, status: :succeeded).count
  end

  test "two racing captures write exactly one charge and both return it" do
    results = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          Payments::Capture.new(Booking.find(@booking.id)).call
        rescue StandardError => error
          error
        end
      end
    end.map(&:value)

    assert results.all? { |result| result.is_a?(Payment) }, results.inspect
    assert_equal 1, results.map(&:id).uniq.size
    assert_equal 1, Payment.where(booking_id: @booking.id, kind: :charge, status: :succeeded).count
    assert_equal 1, BookingEvent.where(booking_id: @booking.id, event_type: :payment_succeeded).count
    assert_equal 1, BookingEvent.where(booking_id: @booking.id, event_type: :confirmed).count
    assert_predicate Booking.uncached { Booking.find(@booking.id) }, :confirmed?
  end

  private

  def held_booking
    build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now
    )
  end
end
