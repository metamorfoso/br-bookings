require "active_support/core_ext/integer/time"

Rails.application.configure do
  # Settings specified here will take precedence over those in config/application.rb.

  # Code is not reloaded between requests.
  config.enable_reloading = false

  # Eager load code on boot for better performance and memory savings (ignored by Rake tasks).
  config.eager_load = true

  # Full error reports are disabled.
  config.consider_all_requests_local = false

  # Turn on fragment caching in view templates.
  config.action_controller.perform_caching = true

  # Cache assets for far-future expiry since they are all digest stamped.
  config.public_file_server.headers = { "cache-control" => "public, max-age=#{1.year.to_i}" }

  # Enable serving of images, stylesheets, and JavaScripts from an asset server.
  # config.asset_host = "http://assets.example.com"

  # Store uploaded files on the host, in the br_bookings_storage Docker
  # volume at /rails/storage. Back up that volume. See docs/deployment.md.
  config.active_storage.service = :local

  # Assume all access to the app is happening through a SSL-terminating reverse proxy.
  # config.assume_ssl = true

  # Force all access to the app over SSL, use Strict-Transport-Security, and use secure cookies.
  # config.force_ssl = true

  # Skip http-to-https redirect for the default health check endpoint.
  # config.ssl_options = { redirect: { exclude: ->(request) { request.path == "/up" } } }

  # Log to STDOUT with the current request id as a default log tag.
  config.log_tags = [ :request_id ]
  config.logger   = ActiveSupport::TaggedLogging.logger(STDOUT)

  # Change to "debug" to log everything (including potentially personally-identifiable information!).
  config.log_level = ENV.fetch("RAILS_LOG_LEVEL", "info")

  # Prevent health checks from clogging up the logs.
  config.silence_healthcheck_path = "/up"

  # Don't log any deprecations.
  config.active_support.report_deprecations = false

  # Replace the default in-process memory cache store with a durable alternative.
  config.cache_store = :solid_cache_store

  # Replace the default in-process and non-durable queuing backend for Active Job.
  config.active_job.queue_adapter = :solid_queue
  config.solid_queue.connects_to = { database: { writing: :queue } }

  # Transactional email is delivered through Amazon SES v2
  # (architecture/03-stack.md §4.8). The identity is verified per region,
  # and the delivery method reads AWS credentials from the environment that
  # Kamal injects. Verification, DNS and the sandbox exit are documented in
  # docs/deployment.md.
  config.action_mailer.delivery_method = :ses_v2
  config.action_mailer.raise_delivery_errors = true

  # Links in email must carry the public host, and the proxy terminates TLS,
  # so the scheme cannot be inferred from the request. The default keeps the
  # Docker asset build working, which boots production without the Kamal env;
  # `config/deploy.yml` sets the real value, and `ses:check` prints it.
  config.action_mailer.default_url_options = {
    host: ENV.fetch("APP_HOST", "45.63.28.238.sslip.io"),
    protocol: "https"
  }

  # The configuration set is optional. When present it enables SES event
  # destinations (bounce and complaint feedback) for every message.
  config.action_mailer.ses_v2_settings = begin
    settings = { region: ENV.fetch("AWS_REGION", "ap-southeast-2") }
    configuration_set = ENV["SES_CONFIGURATION_SET"]
    settings[:configuration_set_name] = configuration_set if configuration_set.present?
    settings
  end

  # Enable locale fallbacks for I18n (makes lookups for any locale fall back to
  # the I18n.default_locale when a translation cannot be found).
  config.i18n.fallbacks = true

  # Do not dump schema after migrations.
  config.active_record.dump_schema_after_migration = false

  # Only use :id for inspections in production.
  config.active_record.attributes_for_inspect = [ :id ]

  # Enable DNS rebinding protection and other `Host` header attacks.
  # config.hosts = [
  #   "example.com",     # Allow requests from example.com
  #   /.*\.example\.com/ # Allow requests from subdomains like `www.example.com`
  # ]
  #
  # Skip DNS rebinding protection for the default health check endpoint.
  # config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
end
