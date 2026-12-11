require "application_system_test_case"

# A handled submit failure must discard the clean draft and re-render the
# form. This is the real-browser path through `BookingForm#submit` and
# `DraftDiscarder`, which takes the lodge advisory lock outside an outer
# transaction.
class BookingDraftFailureTest < ApplicationSystemTestCase
  # The discard takes a transaction-scoped advisory lock. A transactional
  # fixture would supply the transaction and hide the bug this test targets.
  self.use_transactional_tests = false

  START = Time.zone.today + 30

  setup do
    @lodge = build_bookable_lodge(name: "Draft Failure Lodge #{SecureRandom.hex(4)}")
    build_bed(lodge: @lodge, kind: "bunk")
    build_pricing_table(lodge: @lodge)
  end

  teardown do
    next if @lodge.nil?

    booking_ids = Booking.where(lodge_id: @lodge.id).pluck(:id)
    unless booking_ids.empty?
      BedAssignment.where(booking_id: booking_ids).delete_all
      LineItem.where(booking_id: booking_ids).delete_all
      CheckoutAttempt.where(booking_id: booking_ids).delete_all
      Payment.where(booking_id: booking_ids).delete_all
      BookingCreditClaim.where(booking_id: booking_ids).delete_all
      BookingBedRequest.where(booking_id: booking_ids).delete_all
      BookingCancellation.where(booking_id: booking_ids).delete_all
      Booking.where(id: booking_ids).delete_all
    end
    PricingTable.where(scope_kind: "lodge", scope_id: @lodge.id).delete_all
    @lodge.destroy!
  end

  test "a stale quote discards the draft instead of crashing" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    fill_in "Name", with: "Stale Quote Guest"
    fill_in "Email", with: "stale@example.com"
    fill_in "Phone", with: "021 555 0125"
    assert_selector "[data-booking-quote-target='confirm']:not([disabled])"

    # Force the price guard to fail after the draft is created. The request
    # must discard that draft and show the refreshed quote.
    page.execute_script(<<~JS)
      document.querySelector("input[name='quoted_total']").value = "1.00"
    JS

    assert_no_difference -> { Booking.where(status: :draft).count } do
      click_button "Go to payment"
    end

    assert_text(/price changed/i)
    assert_no_selector "h1", text: /exception/i
  end
end
