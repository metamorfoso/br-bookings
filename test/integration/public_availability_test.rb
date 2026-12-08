require "test_helper"

class PublicAvailabilityTest < ActionDispatch::IntegrationTest
  START = Time.zone.today + 30

  setup do
    @lodge = build_bookable_lodge(name: "Available Lodge")
    @bunk = build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    @double = build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  test "the lodge list excludes inactive lodges" do
    build_lodge(name: "Closed Lodge", active: false)

    get root_path

    assert_response :success
    assert_select "a", text: /Available Lodge/
    assert_select "a", text: /Closed Lodge/, count: 0
  end

  test "the availability page renders free counts, the form, and an initial quote" do
    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }

    assert_response :success
    assert_select "table.availability-table", count: 0
    assert_select "h2", text: "Available beds", count: 0
    assert_select "#booking-form .bed-count", text: /free/
    assert_select "#booking-form"
    assert_select "#booking-summary .price-breakdown"
    assert_select "input[name='quoted_total']"
    assert_select "input[name='party_size']", count: 0
  end

  test "no dates renders the booking shell with the bed selector but no price" do
    get availability_lodge_path(@lodge)

    assert_response :success
    assert_select "#booking-form"
    assert_select "input[name='start_date']"
    assert_select "input[name='end_date']"
    assert_select "#booking-summary .price-breakdown", count: 0
    assert_select "input[name='quoted_total']", count: 0
    # The kinds and their totals are known from the lodge before the dates
    # are chosen, so the selector is usable straight away.
    assert_select ".bed-count", count: 2
    assert_select ".bed-count", text: /free/, count: 0
    assert_select ".bed-count", text: /1 bed/
    assert_select "input[name='bed_counts[bunk]'][max='1']"
    assert_select "[data-booking-quote-target='confirm'][disabled]", text: "Go to payment"
    assert_match(/Choose your dates to see a price/, response.body)
  end

  test "the date form reloads with new params" do
    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 3).iso8601 }

    assert_response :success
    assert_select "input[name='start_date'][value='#{START.iso8601}']"
    assert_select "input[name='end_date'][value='#{(START + 3).iso8601}']"
  end

  test "the booking form owns the only date inputs" do
    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }

    assert_select "#booking-form input[name='start_date']", count: 1
    assert_select "#booking-form input[name='end_date']", count: 1
    assert_select "input[name='start_date']", count: 1
    assert_select "input[name='end_date']", count: 1
  end

  test "a date refresh streams only the date-dependent regions" do
    get availability_lodge_path(@lodge),
        params: { start_date: START.iso8601, end_date: (START + 2).iso8601,
                  bed_counts: { "bunk" => "1", "double" => "1" } },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_match(/turbo-stream action="replace" target="booking-choice"/, response.body)
    assert_match(/turbo-stream action="replace" target="booking-terms"/, response.body)
    assert_match(/turbo-stream action="replace" target="booking-summary"/, response.body)
    assert_match(/value="1"[^>]*data-quote-field|data-quote-field[^>]*value="1"/, response.body)
    refute_match(/id="booking-contact"/, response.body)
    refute_match(/name="contact_email"/, response.body)
  end

  test "a date refresh keeps the booking nonce" do
    get availability_lodge_path(@lodge), params: { start_date: START.iso8601, end_date: (START + 2).iso8601 }
    nonce = session[:booking_nonce]

    get availability_lodge_path(@lodge),
        params: { start_date: (START + 1).iso8601, end_date: (START + 3).iso8601 },
        headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_equal nonce, session[:booking_nonce]
  end

  test "invalid dates show errors and no price" do
    get availability_lodge_path(@lodge),
        params: { start_date: (Time.zone.today - 1).iso8601, end_date: Time.zone.today.iso8601 }

    assert_response :success
    assert_select ".errors"
    assert_select "#booking-form input[name='start_date']"
    assert_select "#booking-summary .price-breakdown", count: 0
    # The bed selector stays put while the dates are wrong; only the price
    # and the free counts wait for a valid range.
    assert_select ".bed-count", count: 2
    assert_select ".bed-count", text: /free/, count: 0
  end

  test "an unknown lodge is 404" do
    get availability_lodge_path(SecureRandom.uuid)

    assert_response :not_found
  end

  test "an inactive lodge is 404" do
    inactive = build_lodge(name: "Gone", active: false)

    get availability_lodge_path(inactive)

    assert_response :not_found
  end

  test "the availability page is not cached" do
    get availability_lodge_path(@lodge)

    assert_equal "no-cache", response.headers["Cache-Control"]
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
  end
end
