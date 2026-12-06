require "test_helper"

class PaymentsProviderSelectionTest < ActiveSupport::TestCase
  setup do
    @previous_processor = ENV["PAYMENT_PROCESSOR"]
    @previous_env = Rails.env
  end

  teardown do
    Rails.env = @previous_env
    ENV["PAYMENT_PROCESSOR"] = @previous_processor
    Payments.reset_provider!
  end

  test "the stub provider can run in production" do
    ENV["PAYMENT_PROCESSOR"] = "stub"
    Rails.env = ActiveSupport::StringInquirer.new("production")
    Payments.reset_provider!

    assert_instance_of Payments::Providers::Stub, Payments.provider
    assert_predicate Payments, :configured?
  end

  test "the fake provider stays out of production" do
    ENV["PAYMENT_PROCESSOR"] = "fake"
    Rails.env = ActiveSupport::StringInquirer.new("production")
    Payments.reset_provider!

    assert_instance_of Payments::Providers::Unavailable, Payments.provider
  end
end
