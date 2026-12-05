require "test_helper"
require "stringio"

# The bearer token may appear in the response `Location` header (that is the
# intended access URL), but never in the Rails log. These tests capture both
# log subscribers end to end (architecture/10-payments-plan.md §10.1).
class RedirectLogRedactionTest < ActionDispatch::IntegrationTest
  RAW = "FIXEDrawTOKEN1234567890abc".freeze
  START = Time.zone.today + 30
  TURBO_STREAM = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @io = StringIO.new
    @logger = ActiveSupport::Logger.new(@io)
    @previous_controller_logger = ActionController::Base.logger
    @previous_subscriber_logger = ActiveSupport::LogSubscriber.logger
    @previous_rails_logger = Rails.logger
    ActionController::Base.logger = @logger
    ActiveSupport::LogSubscriber.logger = @logger
    Rails.logger = @logger

    @lodge = build_bookable_lodge(allows_whole_target: true)
    build_bed(lodge: @lodge, kind: "bunk", capacity: 1)
    build_bed(lodge: @lodge, kind: "double", capacity: 2)
    build_pricing_table(lodge: @lodge)
  end

  teardown do
    ActionController::Base.logger = @previous_controller_logger
    ActiveSupport::LogSubscriber.logger = @previous_subscriber_logger
    Rails.logger = @previous_rails_logger
  end

  test "a whole-lodge submit redirects to the token but logs it filtered" do
    get availability_lodge_path(@lodge), params: date_params
    nonce = hidden_value("booking_nonce", response.body)

    params = booking_params(nonce, booking_kind: "lodge", bed_counts: nil)
    post review_bookings_path, params: params, headers: TURBO_STREAM
    total = extract_total(response.body)

    post bookings_path, params: params.merge(quoted_total: total.to_s)

    token = URI.parse(response.location).path.split("/").last
    assert_predicate Booking.find_by_confirmation_token(token), :pending_admin_approval?
    assert_includes response.location, token
    assert_log_is_redacted(token)
  end

  test "payment success redirects to the token but logs it filtered, and the stub body has no token" do
    booking = fixed_token_booking

    get booking_path(RAW)
    get start_booking_payment_path
    follow_redirect!
    refute_includes response.body, RAW

    post booking_payment_path(session_id: request.query_parameters["session_id"])
    perform_payment_jobs
    follow_redirect!

    assert_includes response.location, RAW
    refute_includes @io.string, RAW
    assert_includes @io.string, "/bookings/[FILTERED]"
    assert_predicate booking.reload, :confirmed?
  end

  test "cancellation success redirects to the token but logs it filtered" do
    fixed_token_booking

    post cancel_booking_path,
         params: { token: RAW, reason: "guest_requested", expected_refund_amount: "0.00" }

    assert_includes response.location, RAW
    refute_includes @io.string, RAW
    assert_includes @io.string, "/bookings/[FILTERED]"
  end

  test "the confirmation request path is filtered" do
    fixed_token_booking

    get booking_path(RAW)

    assert_response :success
    refute_includes @io.string, RAW
    assert_includes @io.string, "/bookings/[FILTERED]"
  end

  private

  def fixed_token_booking
    build_submitted_booking(
      lodge: @lodge,
      status: :pending_payment,
      total: BigDecimal("100.00"),
      pending_expires_at: 1.hour.from_now,
      start_date: START,
      end_date: START + 2,
      confirmation_token_hash: Booking.token_hash(RAW)
    )
  end

  def assert_log_is_redacted(token)
    refute_includes @io.string, token
    assert_includes @io.string, "/bookings/[FILTERED]"
  end

  def date_params
    { start_date: START.iso8601, end_date: (START + 2).iso8601 }
  end

  def booking_params(nonce, booking_kind:, bed_counts:)
    {
      lodge_id: @lodge.id,
      start_date: START.iso8601,
      end_date: (START + 2).iso8601,
      booking_kind: booking_kind,
      bed_counts: bed_counts,
      contact_name: "Log Booker",
      contact_email: "log@example.com",
      contact_phone: "021 555 0177",
      booking_nonce: nonce
    }.compact
  end

  def hidden_value(name, body)
    body[/name="#{name}"[^>]*value="([^"]+)"/, 1]
  end

  def extract_total(body)
    body[/name="quoted_total"[^>]*value="([\d.]+)"/, 1].to_d
  end
end
