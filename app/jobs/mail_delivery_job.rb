# Action Mailer's delivery job with a bounded retry for transient SES
# failures.
#
# Solid Queue keeps the job in Postgres, so a process death mid-request does
# not lose the message. A retry covers an SES 5xx or a network blip, which the
# default job would otherwise record as a permanent failure. A duplicate send
# is possible when SES accepted the message but the response was lost; for a
# booking link that is the safer failure.
class MailDeliveryJob < ActionMailer::MailDeliveryJob
  retry_on Aws::SESV2::Errors::ServiceError, wait: :polynomially_longer, attempts: 5
  discard_on ActiveJob::DeserializationError
end
