require "test_helper"

class TokenRedactionTest < ActiveSupport::TestCase
  test "filtered_path redacts a bearer token" do
    request = request_for("/bookings/abc123_-XYZ")

    assert_equal "/bookings/[FILTERED]", request.filtered_path
  end

  test "filtered_path keeps the query string" do
    request = request_for("/bookings/abc123?page=2")

    assert_equal "/bookings/[FILTERED]?page=2", request.filtered_path
  end

  test "filtered_path leaves the static booking routes alone" do
    %w[
      /bookings
      /bookings/payment
      /bookings/payment?x=1
      /bookings/payment/return
      /bookings/pay
      /bookings/review
      /bookings/review?x=1
      /bookings/cancel
    ].each do |path|
      assert_equal path, request_for(path).filtered_path, "expected #{path} to be left unchanged"
    end
  end

  test "the redirect filter redacts absolute and relative token locations" do
    controller_subscriber = ActionController::LogSubscriber.new
    dispatch_subscriber = ActionDispatch::LogSubscriber.new

    [ controller_subscriber, dispatch_subscriber ].each do |subscriber|
      assert_equal "http://www.example.com/bookings/[FILTERED]",
                   redact(subscriber, "http://www.example.com/bookings/abc123_-XYZ")
      assert_equal "/bookings/[FILTERED]",
                   redact(subscriber, "/bookings/abc123_-XYZ")
    end
  end

  test "the redirect filter leaves static locations alone" do
    subscriber = ActionController::LogSubscriber.new

    %w[
      http://www.example.com/bookings/payment
      http://www.example.com/bookings/pay
      http://www.example.com/bookings/payment/return
      http://www.example.com/bookings/review
      http://www.example.com/bookings/cancel
      /bookings
    ].each do |location|
      assert_equal location, redact(subscriber, location)
    end
  end

  private

  def request_for(path)
    ActionDispatch::Request.new(Rack::MockRequest.env_for("http://example.com#{path}"))
  end

  def redact(subscriber, location)
    now = Time.current
    event = ActiveSupport::Notifications::Event.new(
      "redirect_to.action_controller", now, now, "transaction-id", { location: location }
    )

    subscriber.send(:redacted_event, event).payload[:location]
  end
end
