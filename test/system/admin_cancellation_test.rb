require "application_system_test_case"

# The admin refund override journey (architecture/13 section 4.8). The admin
# recalculates with an override, reviews the exact amount, then confirms it.
# This runs through Turbo and the real two-phase forms, which the request
# integration tests cannot exercise.
class AdminCancellationTest < ApplicationSystemTestCase
  START = Time.zone.today + 30

  setup do
    @admin = build_admin_user
    @lodge = build_bookable_lodge
    @booking = build_confirmed_booking(
      lodge: @lodge,
      total: BigDecimal("100.00"),
      start_date: START,
      end_date: START + 2
    )
  end

  test "an admin cancels with a recalculated override and confirms it" do
    sign_in_admin_in_browser

    visit admin_booking_path(@booking)
    click_link "Cancel booking"

    assert_text "Refund preview"
    assert_button "Recalculate refund"

    fill_in "Explanation", with: "Goodwill browser test"
    fill_in "Override refund percentage", with: "75"
    fill_in "Override reason", with: "Goodwill override"
    click_button "Recalculate refund"

    assert_text "Confirm cancellation of #{@booking.reference}"
    assert_text "Refund now"
    assert_text "NZD 75.00"
    assert_button "Cancel booking and refund NZD 75.00"
    assert_predicate @booking.reload, :confirmed?

    click_button "Cancel booking and refund NZD 75.00"

    assert_text "Booking cancelled."
    @booking.reload
    assert_predicate @booking, :cancelled?
    assert_equal BigDecimal("75"), @booking.booking_cancellation.actual_refund_pct
    assert_equal BigDecimal("-75.00"), @booking.payments.refunds.last.amount
  end

  private

  def sign_in_admin_in_browser
    visit admin_login_path
    fill_in "Email", with: @admin.email
    fill_in "Password", with: @admin.password
    click_button "Sign in"
    assert_text "Dashboard"
  end
end
