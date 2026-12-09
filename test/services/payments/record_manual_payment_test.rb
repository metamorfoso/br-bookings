require "test_helper"

class Payments::RecordManualPaymentTest < ActiveSupport::TestCase
  setup do
    @admin = build_admin_user
  end

  test "records one manual charge and confirms the booking" do
    booking = pending_booking

    payment = Payments::RecordManualPayment.new(
      booking, admin: @admin, bank_reference: "TRF-123", received_on: Time.zone.today
    ).call

    assert_equal "manual", payment.processor
    assert_equal "succeeded", payment.status
    assert_equal booking.total, payment.amount
    assert payment.applied_at.present?
    assert_equal "TRF-123", payment.external_id
    assert booking.reload.confirmed?
    assert_equal payment, booking.applied_charge

    event = booking.booking_events.order(:created_at).last
    assert_equal "confirmed", event.event_type
    assert_equal "admin", event.actor_kind
    assert_equal @admin.id, event.actor_identifier
  end

  test "is idempotent on the applied charge" do
    booking = pending_booking

    2.times do
      Payments::RecordManualPayment.new(booking, admin: @admin).call
    end

    assert_equal 1, booking.payments.where(kind: :charge, status: :succeeded).count
  end

  test "refuses an amount that does not equal the total" do
    booking = pending_booking

    assert_raises(Payments::AmountMismatch) do
      Payments::RecordManualPayment.new(booking, admin: @admin, amount: "99.00").call
    end

    assert_equal 0, booking.payments.count
    assert booking.reload.pending_payment?
  end

  test "refuses a lapsed hold" do
    booking = pending_booking(pending_expires_at: 1.minute.ago)

    assert_raises(Payments::HoldExpired) do
      Payments::RecordManualPayment.new(booking, admin: @admin).call
    end

    assert_equal 0, booking.payments.count
  end

  test "refuses a booking that is not awaiting payment" do
    booking = build_submitted_booking(status: :confirmed)

    assert_raises(Payments::NotPayable) do
      Payments::RecordManualPayment.new(booking, admin: @admin).call
    end
  end

  test "returns the existing charge for an already confirmed booking" do
    booking = build_confirmed_booking
    existing = booking.applied_charge

    result = Payments::RecordManualPayment.new(booking, admin: @admin).call

    assert_equal existing, result
    assert_equal 1, booking.payments.where(kind: :charge).count
  end

  private

  def pending_booking(total: BigDecimal("100.00"), pending_expires_at: 1.hour.from_now)
    lodge = build_bookable_lodge
    build_submitted_booking(
      lodge: lodge,
      status: :pending_payment,
      total: total,
      pending_expires_at: pending_expires_at
    )
  end
end
