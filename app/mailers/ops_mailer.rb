# Operational probe for the Amazon SES delivery path.
#
# This is not a booker-facing email. It carries no booking data and no token,
# so it is safe to send to an operator address from any environment. Use it to
# prove the credentials, the verified identity and the queue wiring after a
# deploy or an SES change. See docs/deployment.md.
class OpsMailer < ApplicationMailer
  def probe(to:)
    @sent_at = Time.current
    @delivery_method = ActionMailer::Base.delivery_method
    @region = mailer_settings[:region]
    @link_host = Rails.application.config.action_mailer.default_url_options[:host]

    mail(to: to, subject: "SES probe - #{Rails.env} - #{@sent_at.iso8601}")
  end

  private

  def mailer_settings
    Rails.application.config.action_mailer.ses_v2_settings || {}
  end
end
