require "application_system_test_case"

# The browser journey through the confirmation state model
# (architecture/12-payment-confirmation-states.md §13.8). The queue holds the
# application job, so the page must show `capture_pending` and then move to
# `confirmed` without a full reload.
class PaymentConfirmationTest < ApplicationSystemTestCase
  START = Time.zone.today + 30

  setup do
    @original_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test

    @fake = build_fake_provider
    @original_provider = Payments.provider_override
    Payments.provider_override = @fake

    @lodge = build_bookable_lodge(name: "Confirmation Lodge")
    build_bed(lodge: @lodge, kind: "bunk")
    build_pricing_table(lodge: @lodge)
  end

  teardown do
    Payments.provider_override = @original_provider
    ActiveJob::Base.queue_adapter = @original_adapter
  end

  test "the page shows capture_pending, then confirmed after the application job" do
    token, booking = create_pending_booking

    visit booking_path(token)
    visit start_booking_payment_path

    assert_current_path stub_booking_payment_path, ignore_query: true
    assert_text "Test checkout"
    attempt = CheckoutAttempt.sole
    assert_equal "fake", attempt.provider

    click_button "Pay now (test)"

    assert_current_path booking_payment_return_path, ignore_query: true
    assert_text "Payment received. Confirming your booking..."
    assert_predicate booking.reload, :pending_payment?

    event = StripeEvent.sole
    Payments::ProcessPaymentJob.new.perform(event.id)

    assert_predicate booking.reload, :confirmed?

    using_wait_time(15) do
      assert_text "Your booking is confirmed."
    end

    assert_predicate booking.reload, :confirmed?
    assert_equal 1, booking.payments.applied.count
  end

  private

  def create_pending_booking
    result = BookingCreator.new(
      lodge: @lodge,
      booking_kind: "bed",
      requests: { "bunk" => 1 },
      start_date: START,
      end_date: START + 2,
      contact_name: "Browser Booker",
      contact_email: "browser@example.com",
      contact_phone: "021 555 0177"
    ).call
    BookingSubmitter.new(result.booking).call
    [ result.raw_token, result.booking ]
  end
end
