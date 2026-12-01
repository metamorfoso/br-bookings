require "test_helper"

class BookingCancellerTest < ActiveSupport::TestCase
  setup do
    CancellationPolicyRule.delete_all
    @lodge = build_lodge
  end

  test "cancels a pending payment booking" do
    booking = pending_booking(:pending_payment)

    cancellation = cancel(booking, expected_refund_amount: 0)

    assert_predicate booking.reload, :cancelled?
    assert_equal booking, cancellation.booking
    assert_equal "self_service", cancellation.cancelled_by_kind
    assert_equal "not_applicable", cancellation.policy_snapshot!.matched_via
  end

  test "cancels a pending approval booking" do
    booking = pending_booking(:pending_admin_approval)

    cancellation = cancel(booking, expected_refund_amount: 0)

    assert_predicate booking.reload, :cancelled?
    assert_equal BigDecimal("0"), cancellation.actual_refund_amount
  end

  test "cancels a confirmed booking" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    cancellation = cancel(booking, expected_refund_amount: BigDecimal("50.00"))

    assert_predicate booking.reload, :cancelled?
    assert_equal BigDecimal("50"), cancellation.actual_refund_pct
    assert_equal BigDecimal("50.00"), cancellation.actual_refund_amount
  end

  test "writes the snapshot and version one" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    cancellation = cancel(booking, expected_refund_amount: BigDecimal("50.00"))

    assert_equal 1, cancellation.policy_snapshot_version
    assert_equal BigDecimal("50.00"), cancellation.policy_snapshot!.refund_amount
    assert_equal 50.0, cancellation.policy_snapshot!.computed_refund_pct
  end

  test "a pending cancellation records no refund and no payment" do
    booking = pending_booking(:pending_payment)

    assert_no_difference -> { Payment.count } do
      cancel(booking, expected_refund_amount: 0)
    end

    assert_equal BigDecimal("0"), booking.reload.booking_cancellation.actual_refund_amount
    assert_nil booking.booking_cancellation.refund_payment
  end

  test "a confirmed cancellation writes a negative refund payment" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    cancellation = cancel(booking, expected_refund_amount: BigDecimal("50.00"))
    payment = booking.payments.refunds.last

    assert_equal BigDecimal("-50.00"), payment.amount
    assert_equal "succeeded", payment.status
    assert_equal "stub", payment.processor
    assert_equal cancellation, payment.refunded_by_cancellation
    assert_equal payment, cancellation.refund_payment
  end

  test "a zero refund writes no payment" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 0)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    assert_no_difference -> { Payment.count } do
      cancel(booking, expected_refund_amount: 0)
    end

    assert_not booking.booking_events.exists?(event_type: :refund_processed)
  end

  test "a confirmed booking with no charge is refused" do
    booking = confirmed_without_charge

    assert_raises(NoChargeToRefund) do
      cancel(booking, expected_refund_amount: 0)
    end
    assert_predicate booking.reload, :confirmed?
  end

  test "a failed charge is not refundable" do
    booking = confirmed_without_charge
    build_charge(booking: booking, status: "failed")

    assert_raises(NoChargeToRefund) do
      cancel(booking, expected_refund_amount: 0)
    end
  end

  test "releases every bed assignment" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))
    bed = build_bed(lodge: @lodge)
    two_nights(booking, bed).each { |date| booking.bed_assignments.create!(bed: bed, night_date: date) }

    cancel(booking, expected_refund_amount: BigDecimal("50.00"))

    assert_equal 0, booking.bed_assignments.reload.count
  end

  test "records cancelled, beds released and refund processed" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))
    bed = build_bed(lodge: @lodge)
    two_nights(booking, bed).each { |date| booking.bed_assignments.create!(bed: bed, night_date: date) }

    cancel(booking, expected_refund_amount: BigDecimal("50.00"))

    event_types = booking.booking_events.ordered.pluck(:event_type)

    assert_equal %w[cancelled beds_released refund_processed], event_types
  end

  test "an admin cancellation is attributed to the admin on every event" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    admin = build_admin_user
    booking = confirmed_booking(total: BigDecimal("100.00"))
    bed = build_bed(lodge: @lodge)
    two_nights(booking, bed).each { |date| booking.bed_assignments.create!(bed: bed, night_date: date) }

    cancellation = cancel(booking, actor: admin, reason: :admin_cancelled,
                                   expected_refund_amount: BigDecimal("50.00"))

    assert_equal "admin", cancellation.cancelled_by_kind
    assert_equal admin, cancellation.cancelled_by_admin

    booking.booking_events.ordered.each do |event|
      assert_equal "admin", event.actor_kind
      assert_equal admin.id, event.actor_identifier
    end
  end

  test "a self-service guest cancellation is attributed to the guest" do
    booking = pending_booking(:pending_payment, contact_email: "guest@example.com")

    cancel(booking, expected_refund_amount: 0)

    event = booking.booking_events.ordered.last
    assert_equal "guest", event.actor_kind
    assert_equal "guest@example.com", event.actor_identifier
  end

  test "a self-service member cancellation uses the shared credential" do
    booking = pending_booking(:pending_payment, is_member_booking: true)

    cancel(booking, expected_refund_amount: 0)

    event = booking.booking_events.ordered.last
    assert_equal "member", event.actor_kind
    assert_equal Booking::SHARED_MEMBER_CREDENTIAL, event.actor_identifier
  end

  test "a self-service cancellation leaves the admin field nil" do
    booking = pending_booking(:pending_payment)

    cancellation = cancel(booking, expected_refund_amount: 0)

    assert_nil cancellation.cancelled_by_admin_id
  end

  test "other requires an explanation" do
    booking = pending_booking(:pending_payment)

    assert_raises(ActiveRecord::RecordInvalid) do
      cancel(booking, reason: :other, expected_refund_amount: 0)
    end
    assert_predicate booking.reload, :pending_payment?
  end

  test "other with an explanation is accepted" do
    booking = pending_booking(:pending_payment)

    cancellation = cancel(booking, reason: :other, explanation: "Change of plans",
                                   expected_refund_amount: 0)

    assert_equal "Change of plans", cancellation.explanation
  end

  test "a self-service override is refused" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    assert_raises(RefundOverrideNotPermitted) do
      cancel(booking, actual_refund_pct: 75, expected_refund_amount: BigDecimal("75.00"))
    end
    assert_predicate booking.reload, :confirmed?
  end

  test "an admin override without a reason is refused" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))
    admin = build_admin_user

    assert_raises(RefundOverrideReasonRequired) do
      cancel(booking, actor: admin, reason: :admin_cancelled, actual_refund_pct: 75,
                      expected_refund_amount: BigDecimal("75.00"))
    end
  end

  test "an admin override with a reason is recorded" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))
    admin = build_admin_user

    cancellation = cancel(booking, actor: admin, reason: :admin_cancelled,
                                   actual_refund_pct: 75, override_reason: "Goodwill",
                                   expected_refund_amount: BigDecimal("75.00"))

    assert_equal BigDecimal("75"), cancellation.actual_refund_pct
    assert_equal "Goodwill", cancellation.policy_snapshot!.override_reason
    assert_equal BigDecimal("-75.00"), booking.payments.refunds.last.amount
  end

  test "an admin can override a no-rule cancellation" do
    booking = confirmed_booking(total: BigDecimal("100.00"))
    admin = build_admin_user

    cancellation = cancel(booking, actor: admin, reason: :admin_cancelled,
                                   actual_refund_pct: 75, override_reason: "Goodwill",
                                   expected_refund_amount: BigDecimal("75.00"))

    assert_equal "none", cancellation.policy_snapshot!.matched_via
    assert_equal BigDecimal("75.00"), cancellation.policy_snapshot!.refund_amount
  end

  test "a stale expected refund is refused without writing" do
    build_cancellation_rule(days_before_check_in_min: 0, refund_percentage: 50)
    booking = confirmed_booking(total: BigDecimal("100.00"))

    assert_no_difference -> { BookingCancellation.count } do
      assert_raises(RefundChanged) do
        cancel(booking, expected_refund_amount: BigDecimal("40.00"))
      end
    end
    assert_predicate booking.reload, :confirmed?
  end

  test "a second cancellation is refused" do
    booking = pending_booking(:pending_payment)
    cancel(booking, expected_refund_amount: 0)

    assert_no_difference -> { BookingCancellation.count } do
      assert_raises(CancellationAlreadyExists) do
        cancel(booking.reload, expected_refund_amount: 0)
      end
    end
  end

  test "a booking past check-in cannot be cancelled" do
    start = Time.zone.today - 1
    booking = build_confirmed_booking(
      lodge: @lodge, total: BigDecimal("100.00"), start_date: start, end_date: start + 2
    )

    assert_raises(CancellationDeadlinePassed) do
      cancel(booking, expected_refund_amount: 0)
    end
  end

  test "a draft cannot be cancelled" do
    booking = build_booking(lodge: @lodge)

    assert_raises(CancellationNotAllowed) do
      cancel(booking, expected_refund_amount: 0)
    end
  end

  test "a completed booking cannot be cancelled" do
    booking = build_submitted_booking(lodge: @lodge, status: :completed)

    assert_raises(CancellationNotAllowed) do
      cancel(booking, expected_refund_amount: 0)
    end
  end

  test "a pending booking cannot be overridden" do
    booking = pending_booking(:pending_payment)
    admin = build_admin_user

    assert_raises(RefundOverrideNotPermitted) do
      cancel(booking, actor: admin, reason: :admin_cancelled, actual_refund_pct: 10,
                      expected_refund_amount: BigDecimal("10.00"))
    end
  end

  test "cancelling clears the pending hold expiry without an extra event" do
    booking = pending_booking(:pending_payment)
    booking.update_columns(pending_expires_at: 1.hour.from_now)

    cancel(booking, expected_refund_amount: 0)

    assert_nil booking.reload.pending_expires_at
    assert_equal %w[cancelled], booking.booking_events.ordered.pluck(:event_type)
  end

  private

  def cancel(booking, **options)
    BookingCanceller.new(
      booking,
      **{ actor: :self_service, reason: :guest_requested }.merge(options)
    ).call
  end

  def pending_booking(status, **attributes)
    start = Time.zone.today + 30
    build_submitted_booking(
      lodge: @lodge, status: status, total: BigDecimal("100.00"),
      start_date: start, end_date: start + 2, **attributes
    )
  end

  def confirmed_booking(total:, **attributes)
    start = Time.zone.today + 30
    build_confirmed_booking(
      lodge: @lodge, total: total, start_date: start, end_date: start + 2, **attributes
    )
  end

  def confirmed_without_charge
    start = Time.zone.today + 30
    build_submitted_booking(
      lodge: @lodge, status: :confirmed, total: BigDecimal("100.00"),
      start_date: start, end_date: start + 2
    )
  end

  def two_nights(booking, bed)
    booking.start_date.upto(booking.end_date - 1).to_a
  end
end
