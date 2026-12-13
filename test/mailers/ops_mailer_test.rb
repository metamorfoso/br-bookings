require "test_helper"

class OpsMailerTest < ActionMailer::TestCase
  test "probe describes the configured delivery path" do
    email = OpsMailer.probe(to: "ops@example.com")

    assert_equal [ "ops@example.com" ], email.to
    assert_equal [ "bookings@example.com" ], email.from
    assert_match "SES probe - test - ", email.subject
    assert_match "Delivery method: test", email.text_part.body.to_s
    assert_match "Link host: example.com", email.text_part.body.to_s
  end

  test "probe delivers through the test delivery method" do
    assert_emails 1 do
      OpsMailer.probe(to: "ops@example.com").deliver_now
    end
  end

  test "probe is queued through the app's delivery job" do
    job = OpsMailer.probe(to: "ops@example.com").deliver_later

    assert_instance_of MailDeliveryJob, job
    assert_not MailDeliveryJob.log_arguments
  end

  test "transient SES errors retry and permanent ones do not" do
    retried = MailDeliveryJob.rescue_handlers.map { |handler| handler.first.to_s }

    assert_includes retried, "Aws::SESV2::Errors::TooManyRequestsException"
    assert_includes retried, "Aws::SESV2::Errors::InternalServiceErrorException"
    assert_includes retried, "Seahorse::Client::NetworkingError"
    assert_includes retried, "Timeout::Error"
    refute_includes retried, "Aws::SESV2::Errors::MessageRejected"
    refute_includes retried, "Aws::SESV2::Errors::AccessDeniedException"
  end
end
