# Base class for booker-facing email.
#
# Delivery is Amazon SES v2 (config/environments/production.rb). The From
# address must belong to the verified SES identity or the send is rejected,
# so it is configuration rather than a constant. `bookings@example.com` is a
# visible placeholder: it can never be a verified identity, which makes a
# missing `MAILER_FROM` fail loudly instead of sending from a wrong address.
class ApplicationMailer < ActionMailer::Base
  default from: ENV.fetch("MAILER_FROM", "bookings@example.com")
  layout "mailer"
end
