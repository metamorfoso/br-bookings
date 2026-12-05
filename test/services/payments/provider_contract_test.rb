require "test_helper"

# The shared provider contract (architecture/12-payment-confirmation-states.md
# §13.1). Every adapter must pass these examples. CI runs the fake; the
# Stripe adapter runs them only in the opt-in sandbox job.
class PaymentsProviderContractTest < ActiveSupport::TestCase
  setup do
    @provider = Payments::Providers::Fake.new
    @lodge = build_lodge
    @booking = build_submitted_booking(
      lodge: @lodge,
      total: BigDecimal("123.45"),
      pending_expires_at: 1.hour.from_now
    )
  end

  test "create_session returns an opaque id, a url and the booking reference" do
    session = @provider.create_session(booking: @booking)

    assert_match(/\Acs_/, session.id)
    assert session.url.present?
    assert_equal @booking.id, session.client_reference_id
    assert_equal 12_345, session.amount_total
    assert_equal @booking.currency.downcase, session.currency
    assert_equal "open", session.status
    assert_equal "unpaid", session.payment_status
  end

  test "create_session expires no sooner than thirty minutes and no later than a day" do
    session = @provider.create_session(booking: @booking)

    assert_operator session.expires_at, :>=, 30.minutes.from_now - 1.second
    assert_operator session.expires_at, :<=, 24.hours.from_now + 1.second
  end

  test "retrieve_session returns the same fields for a live id" do
    session = @provider.create_session(booking: @booking)

    found = @provider.retrieve_session(session_id: session.id)

    assert_equal session.id, found.id
    assert_equal session.amount_total, found.amount_total
    assert_equal session.currency, found.currency
    assert_equal "open", found.status
  end

  test "retrieve_session returns nil for an unknown or expired id" do
    assert_nil @provider.retrieve_session(session_id: "cs_missing")

    session = @provider.create_session(booking: @booking)
    @provider.expire_session(session_id: session.id)

    assert_equal "expired", @provider.retrieve_session(session_id: session.id).status
  end

  test "retrieve_session raises ProviderError on a timeout" do
    session = @provider.create_session(booking: @booking)
    @provider.fail_next_retrieve

    assert_raises(Payments::ProviderError) do
      @provider.retrieve_session(session_id: session.id)
    end
  end

  test "expire_session makes the session unpayable and is idempotent" do
    session = @provider.create_session(booking: @booking)

    @provider.expire_session(session_id: session.id)
    @provider.expire_session(session_id: session.id)

    assert_equal "expired", @provider.retrieve_session(session_id: session.id).status
  end

  test "parse_event accepts a signed body and rejects a tampered body" do
    session = @provider.create_session(booking: @booking)
    @provider.order = :redirect_first
    @provider.pay!(session.id)
    payload = @provider.held_events.last.to_json

    event = @provider.parse_event(payload: payload, signature: Payments::WebhookSignature.sign(payload))

    assert_match(/\Aevt_/, event.id)
    assert_equal "checkout.session.completed", event.type
    assert_equal session.id, event.checkout_session_id

    assert_raises(Payments::ProviderError) do
      @provider.parse_event(payload: payload + " ", signature: Payments::WebhookSignature.sign(payload))
    end
  end
end
