require "application_system_test_case"

# The full public path, exercised in a real browser. The request-level
# integration tests cannot catch a Turbo frame swallowing a redirect or a
# Stimulus validation message, so this test covers both.
class BookingFlowTest < ApplicationSystemTestCase
  START = Time.zone.today + 30
  NEW_START = START + 2
  NEW_END = START + 4

  setup do
    # The stub webhook confirms through the real job. Run jobs inline so the
    # browser journey reaches a confirmed booking without a worker process.
    @original_queue_adapter = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :inline

    @lodge = build_bookable_lodge(name: "E2E Lodge")
    build_bed(lodge: @lodge, kind: "bunk")
    build_bed(lodge: @lodge, kind: "bunk")
    build_pricing_table(
      lodge: @lodge,
      cells: { "bed" => { "weekday" => 70.0, "saturday" => 80.0 } }
    )
  end

  test "a guest changes dates and completes a booking" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    assert_text "E2E Lodge"
    assert_no_selector ".summary-message"

    fill_in "Name", with: "E2E Guest"
    fill_in "Email", with: "e2e@example.com"
    fill_in "Phone", with: "021 555 0100"

    page.execute_script(<<~JS)
      window.__e2eNoReload = true
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      start.value = "#{NEW_START.iso8601}"
      end.value = "#{NEW_END.iso8601}"
      end.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "2 nights"
    assert_equal true, page.evaluate_script("window.__e2eNoReload")
    assert_field "Name", with: "E2E Guest"
    assert_text "Cancellation policy"

    find("input[name='bed_counts[bunk]']").set("2")
    assert_text "2 nights, 2 beds."
    assert_selector "[data-booking-quote-target='confirm']:not([disabled])"

    click_button "Go to payment"

    assert_current_path stub_booking_payment_path, ignore_query: true
    assert_selector "header.site-header"
    assert_text(/stub payment provider/i)
    assert_text "Test checkout"

    booking = Booking.order(:created_at).last
    assert_predicate booking, :pending_payment?
    assert_equal "E2E Guest", booking.contact_name
    assert_equal 2, booking.bed_count

    click_button "Pay now (test)"

    assert_text "Your booking is confirmed."
    assert_text booking.reference
    assert_match %r{\A/bookings/[A-Za-z0-9_-]+\z}, current_path
    assert_selector "header.site-header"
    assert_predicate booking.reload, :confirmed?
  end

  test "a member enters the shared credential and books with a work-party code" do
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"

    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    assert_no_field "Work-party credit code"

    find("summary", text: "Member sign in").click
    fill_in "Member credential", with: "s3cret"
    click_button "Enter member mode"

    assert_text "Member mode"
    assert_field "Work-party credit code"

    member_path = current_path
    click_button "Leave member mode"

    assert_current_path member_path, ignore_query: true

    find("summary", text: "Member sign in").click
    assert_field "Member credential"
    fill_in "Member credential", with: "s3cret"
    click_button "Enter member mode"
    assert_text "Member mode"

    fill_in "Name", with: "E2E Member"
    fill_in "Email", with: "member@example.com"
    fill_in "Phone", with: "021 555 0101"
    find("input[name='bed_counts[bunk]']").set("1")

    select "RM60 — 6 days work party", from: "Work-party credit code"

    assert_selector "[data-booking-quote-target='confirm']:not([disabled])"

    click_button "Go to payment"

    assert_current_path stub_booking_payment_path, ignore_query: true

    booking = Booking.order(:created_at).last
    assert_predicate booking, :pending_payment?
    assert booking.is_member_booking?
    assert_equal [ 6 ], booking.credit_claims.map(&:credits)
    assert_equal [ "RM60" ], booking.discount_snapshot["claims"].map { |claim| claim["tier_code"] }
    assert_operator booking.discount_amount, :>, 0

    click_button "Pay now (test)"

    assert_text "Your booking is confirmed."
    assert_text booking.reference
    assert_predicate booking.reload, :confirmed?
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end

  test "a member gives each bunk its own work-party code" do
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"

    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    find("summary", text: "Member sign in").click
    fill_in "Member credential", with: "s3cret"
    click_button "Enter member mode"

    fill_in "Name", with: "E2E Family"
    fill_in "Email", with: "family@example.com"
    fill_in "Phone", with: "021 555 0102"

    assert_no_button "Use a specific code for each bed"

    find("input[name='bed_counts[bunk]']").set("2")
    assert_button "Use a specific code for each bed"
    click_button "Use a specific code for each bed"

    assert_selector "select[name='per_bunk_codes[bunk-0]']"
    assert_no_field "Work-party credit code"
    assert_button "Use the same code for all beds"

    find("select[name='per_bunk_codes[bunk-0]']").select("RM60 — 6 days work party")
    find("select[name='per_bunk_codes[bunk-1]']").select("RM30 — 0 days work party")

    # The summary shows one discount line per code, which is the point of
    # letting the booking carry a mixed party.
    assert_text "RM60 (1 bed)"
    assert_text "RM30 (1 bed)"

    click_button "Go to payment"

    assert_current_path stub_booking_payment_path, ignore_query: true

    booking = Booking.order(:created_at).last
    assert_equal [ 6, 1 ], booking.credit_claims.map(&:credits)
    assert_equal [ 1, 1 ], booking.credit_claims.map(&:bed_count)
    assert_equal %w[RM60 RM30],
                 booking.discount_snapshot["claims"].map { |claim| claim["tier_code"] }
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end

  test "a member leaves one bunk without work-party credits" do
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"

    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    find("summary", text: "Member sign in").click
    fill_in "Member credential", with: "s3cret"
    click_button "Enter member mode"

    fill_in "Name", with: "E2E Zero Credit"
    fill_in "Email", with: "zero@example.com"
    fill_in "Phone", with: "021 555 0103"

    find("input[name='bed_counts[bunk]']").set("2")
    click_button "Use a specific code for each bed"

    find("select[name='per_bunk_codes[bunk-0]']").select("RM60 — 6 days work party")
    # The second bunk keeps its blank choice, which means no work-party
    # credits. It must still submit and price as the zero-credit member tier.

    assert_text "Member discount (RM60)"
    assert_selector "[data-booking-quote-target='confirm']:not([disabled])"

    click_button "Go to payment"

    assert_current_path stub_booking_payment_path, ignore_query: true
    booking = Booking.order(:created_at).last
    assert_equal [ 6, 0 ], booking.credit_claims.map(&:credits)
    assert_equal [ 1, 1 ], booking.credit_claims.map(&:bed_count)
    assert_equal %w[RM60 member_zero],
                 booking.discount_snapshot["claims"].map { |claim| claim["tier_code"] }
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end

  test "a split falls back to one code when the party shrinks to one bed" do
    previous = ENV["MEMBER_BOOKING_CREDENTIAL"]
    ENV["MEMBER_BOOKING_CREDENTIAL"] = "s3cret"

    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    find("summary", text: "Member sign in").click
    fill_in "Member credential", with: "s3cret"
    click_button "Enter member mode"

    find("input[name='bed_counts[bunk]']").set("2")
    click_button "Use a specific code for each bed"
    find("select[name='per_bunk_codes[bunk-0]']").select("RM60 — 6 days work party")

    find("input[name='bed_counts[bunk]']").set("1")

    assert_no_button "Use the same code for all beds"
    assert_no_selector "select[name='per_bunk_codes[bunk-0]']"
    assert_field "Work-party credit code", with: "RM60"
  ensure
    ENV["MEMBER_BOOKING_CREDENTIAL"] = previous
  end

  test "a start date past the current end does not wipe the form" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    fill_in "Name", with: "Transition Guest"
    fill_in "Email", with: "transition@example.com"
    fill_in "Phone", with: "021 555 0111"

    page.execute_script(<<~JS)
      window.__e2eNoReload = true
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      start.value = "#{NEW_START.iso8601}"
      start.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "Check-out must be after check-in."
    assert_equal true, page.evaluate_script("window.__e2eNoReload")
    assert_field "Name", with: "Transition Guest"

    page.execute_script(<<~JS)
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      end.value = "#{NEW_END.iso8601}"
      end.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "2 nights"
    assert_field "Name", with: "Transition Guest"
  end

  test "the free count swaps for an inline spinner while availability loads" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    assert_no_selector ".date-pending"
    assert_no_text "Updating availability…"
    assert_selector ".bed-count .bed-free .spinner[hidden]", visible: :all

    # Slow the availability request enough to observe the pending state.
    page.execute_script(<<~JS)
      const realFetch = window.fetch
      window.fetch = (...args) =>
        new Promise((resolve) => setTimeout(() => resolve(realFetch(...args)), 700))
    JS

    page.execute_script(<<~JS)
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      end.value = "#{(START + 2).iso8601}"
      end.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_selector "[data-availability-dates-target='pending']:not([hidden])", visible: :all
    assert_selector "[data-availability-dates-target='free'][hidden]", visible: :all
    assert_selector "[data-availability-dates-target='free']:not([hidden])", visible: :all
  end

  test "the date inputs keep their width while dates are chosen" do
    visit availability_lodge_path(@lodge)

    widths = lambda do
      page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll(".date-form input[type='date']"))
          .map((input) => Math.round(input.getBoundingClientRect().width))
      JS
    end

    before = widths.call

    page.execute_script(<<~JS)
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      start.value = "#{START.iso8601}"
      start.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_equal before, widths.call
  end

  test "the bed selector is usable before dates and keeps its place when availability loads" do
    visit availability_lodge_path(@lodge)

    assert_selector "input[name='bed_counts[bunk]']"
    assert_no_text "free"

    page.execute_script(<<~JS)
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      start.value = "#{START.iso8601}"
      end.value = "#{(START + 1).iso8601}"
      end.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "2 free"
    assert_selector "input[name='bed_counts[bunk]']"
    assert_equal "2", find("input[name='bed_counts[bunk]']")["max"]
  end

  test "reloading a dated page keeps the bed count inputs visible" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    assert_selector "input[name='bed_counts[bunk]']"

    page.refresh

    assert_selector "input[name='bed_counts[bunk]']"
  end

  test "an over-request is blocked before it reaches the server" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    find("input[name='bed_counts[bunk]']").set("3")

    assert_text "Value must be less than or equal to 2."
    assert_selector "[data-booking-quote-target='confirm'][disabled]"
    refute_match(/2 beds/, page.text)
  end

  test "changing dates refreshes only the date-dependent parts" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    fill_in "Name", with: "Keep Me"
    fill_in "Email", with: "keep@example.com"
    fill_in "Phone", with: "021 555 0123"
    find("input[name='bed_counts[bunk]']").set("2")
    assert_text "2 beds."

    page.execute_script(<<~JS)
      window.__e2eNoReload = true
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      start.value = "#{NEW_START.iso8601}"
      end.value = "#{NEW_END.iso8601}"
      end.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "2 nights"
    assert_field "Name", with: "Keep Me"
    assert_field "Email", with: "keep@example.com"
    assert_field "Phone", with: "021 555 0123"
    assert_equal "2", find("input[name='bed_counts[bunk]']").value
    assert_equal true, page.evaluate_script("window.__e2eNoReload")
  end

  test "an invalid date range is blocked even if the button is forced" do
    visit availability_lodge_path(
      @lodge,
      start_date: START.iso8601,
      end_date: (START + 1).iso8601
    )

    fill_in "Name", with: "Blocked Guest"
    fill_in "Email", with: "blocked@example.com"
    fill_in "Phone", with: "021 555 0124"

    page.execute_script(<<~JS)
      const start = document.querySelector("input[name='start_date']:not([type=hidden])")
      const end = document.querySelector("input[name='end_date']:not([type=hidden])")
      start.value = end.value
      start.dispatchEvent(new Event("change", { bubbles: true }))
    JS

    assert_text "Check-out must be after check-in."
    assert_selector "[data-booking-quote-target='confirm'][disabled]"

    assert_no_difference -> { Booking.count } do
      page.execute_script(<<~JS)
        const button = document.querySelector("[data-booking-quote-target='confirm']")
        button.disabled = false
        button.click()
      JS
      sleep 0.5
    end

    assert_current_path availability_lodge_path(@lodge), ignore_query: true
  end

  teardown do
    ActiveJob::Base.queue_adapter = @original_queue_adapter
  end
end
