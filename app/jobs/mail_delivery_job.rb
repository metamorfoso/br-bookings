# Action Mailer's delivery job with retries for transient SES failures.
#
# Solid Queue keeps the job in Postgres, so a process death mid-request does
# not lose the message. The retries cover throttling, an SES internal error,
# and a network timeout. Permanent failures (a rejected message, a bad
# identity, a paused account, a credentials error) are not retried, because
# repeating them only delays the alert.
#
# A duplicate send is possible when SES accepted the message but the response
# was lost; for a booking link that is the safer failure.
class MailDeliveryJob < ActionMailer::MailDeliveryJob
  # The arguments can carry the raw confirmation token. Keep it out of the log
  # without turning argument logging off for every other job.
  self.log_arguments = false

  retry_on Aws::SESV2::Errors::TooManyRequestsException, wait: :polynomially_longer, attempts: 5
  retry_on Aws::SESV2::Errors::InternalServiceErrorException, wait: :polynomially_longer, attempts: 5
  retry_on Seahorse::Client::NetworkingError, wait: :polynomially_longer, attempts: 3
  retry_on Timeout::Error, wait: :polynomially_longer, attempts: 3

  discard_on ActiveJob::DeserializationError
end
