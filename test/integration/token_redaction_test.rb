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
    assert_equal "/bookings/confirmation", request_for("/bookings/confirmation").filtered_path
    assert_equal "/bookings/confirmation?x=1", request_for("/bookings/confirmation?x=1").filtered_path
    assert_equal "/bookings/cancel", request_for("/bookings/cancel").filtered_path
    assert_equal "/bookings", request_for("/bookings").filtered_path
  end

  private

  def request_for(path)
    ActionDispatch::Request.new(Rack::MockRequest.env_for("http://example.com#{path}"))
  end
end
