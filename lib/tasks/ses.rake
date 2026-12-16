# Amazon SES delivery checks (docs/deployment.md).
#
# `check` is safe to run anywhere: it prints configuration, never secrets.
# `send` and `queue` deliver a tokenless probe through the configured
# Action Mailer delivery method, and refuse to run when that method is not
# SES, because a swallowed send would read as success.
namespace :ses do
  # Both delivery tasks exist to exercise SES. A :test or :smtp delivery would
  # either swallow the message or fail silently in development.
  require_ses_delivery = lambda do
    method = ActionMailer::Base.delivery_method
    unless method == :ses_v2
      abort "Delivery method is #{method.inspect}. Set MAIL_DELIVERY=ses_v2 or run in production."
    end

    unless ActionMailer::Base.raise_delivery_errors
      abort "raise_delivery_errors is false, so a failed send would be silent."
    end
  end

  desc "Print the Amazon SES delivery configuration"
  task check: :environment do
    config = Rails.application.config.action_mailer
    settings = config.ses_v2_settings || {}
    url_options = config.default_url_options || {}
    from = ApplicationMailer.default[:from]

    puts "environment:        #{Rails.env}"
    puts "delivery method:    #{ActionMailer::Base.delivery_method}"
    puts "perform deliveries: #{ActionMailer::Base.perform_deliveries}"
    puts "raise errors:       #{ActionMailer::Base.raise_delivery_errors}"
    puts "from:               #{from}"
    puts "link host:          #{url_options[:host]}"
    puts "ses region:         #{settings[:region] || "(not set)"}"
    puts "configuration set:  #{settings[:configuration_set_name] || "(none)"}"
    puts "aws access key:     #{ENV["AWS_ACCESS_KEY_ID"].present? ? "set" : "missing"}"
    puts "delivery job:       #{ActionMailer::Base.delivery_job}"
    puts "queue adapter:      #{ActiveJob::Base.queue_adapter.class.name}"

    if Rails.env.production? && from == "bookings@example.com"
      abort "MAILER_FROM is not set. Every send would be rejected by SES."
    end
  end

  desc "Send a probe email synchronously through SES"
  task :send, [ :to ] => :environment do |_task, args|
    to = args[:to].presence || abort("Usage: bin/rails 'ses:send[you@example.com]'")
    require_ses_delivery.call

    message = OpsMailer.probe(to: to).deliver_now

    if message[:ses_message_id].blank?
      abort "SES did not return a message id. The message was not accepted."
    end

    puts "Sent to #{Array(message.to).join(", ")}"
    puts "SES message id: #{message[:ses_message_id]}"
    puts "Message id:     #{message.message_id}"
  end

  desc "Enqueue a probe email through Active Job"
  task :queue, [ :to ] => :environment do |_task, args|
    to = args[:to].presence || abort("Usage: bin/rails 'ses:queue[you@example.com]'")
    require_ses_delivery.call

    job = OpsMailer.probe(to: to).deliver_later

    puts "Enqueued #{job.job_id} for #{to}"
    puts "Queue adapter: #{ActiveJob::Base.queue_adapter.class.name}"

    unless ActiveJob::Base.queue_adapter.is_a?(ActiveJob::QueueAdapters::SolidQueueAdapter)
      puts "This adapter may not survive process exit. Only Solid Queue proves pickup."
    end
  end
end
