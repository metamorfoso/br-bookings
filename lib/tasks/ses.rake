# Amazon SES delivery checks (docs/deployment.md).
#
# `check` is safe to run anywhere: it prints configuration, never secrets.
# `send` and `queue` deliver a tokenless probe through the configured
# Action Mailer delivery method, which is Amazon SES v2 in production.
namespace :ses do
  desc "Print the Amazon SES delivery configuration"
  task check: :environment do
    config = Rails.application.config.action_mailer
    settings = config.ses_v2_settings || {}
    url_options = config.default_url_options || {}

    puts "environment:        #{Rails.env}"
    puts "delivery method:    #{ActionMailer::Base.delivery_method}"
    puts "perform deliveries: #{ActionMailer::Base.perform_deliveries}"
    puts "raise errors:       #{ActionMailer::Base.raise_delivery_errors}"
    puts "from:               #{ApplicationMailer.default[:from]}"
    puts "link host:          #{url_options[:host]}"
    puts "ses region:         #{settings[:region] || "(not set)"}"
    puts "configuration set:  #{settings[:configuration_set_name] || "(none)"}"
    puts "aws access key:     #{ENV["AWS_ACCESS_KEY_ID"].present? ? "set" : "missing"}"
    puts "delivery job:       #{ActionMailer::Base.delivery_job}"
    puts "queue adapter:      #{ActiveJob::Base.queue_adapter.class.name}"
  end

  desc "Send a probe email synchronously"
  task :send, [ :to ] => :environment do |_task, args|
    to = args[:to].presence || abort("Usage: bin/rails 'ses:send[you@example.com]'")

    message = OpsMailer.probe(to: to).deliver_now

    puts "Sent to #{Array(message.to).join(", ")}"
    puts "SES message id: #{message[:ses_message_id]}"
    puts "Message id:     #{message.message_id}"
  end

  desc "Enqueue a probe email through Active Job"
  task :queue, [ :to ] => :environment do |_task, args|
    to = args[:to].presence || abort("Usage: bin/rails 'ses:queue[you@example.com]'")

    job = OpsMailer.probe(to: to).deliver_later

    puts "Enqueued #{job.job_id} for #{to}"
  end
end
