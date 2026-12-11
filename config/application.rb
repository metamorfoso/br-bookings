require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module BrBookings
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # --- Domain-driven configuration ---
    # See architecture/03-stack.md §4.2 for the rationale behind each block.

    # Every entity in the domain model uses a UUID primary key.
    # https://guides.rubyonrails.org/active_record_migrations.html#uuid-primary-keys
    config.generators do |g|
      g.orm :active_record, primary_key_type: :uuid
    end

    # The club operates in NZ; all timestamps and dates are in NZ time.
    config.time_zone = "Auckland"
    # Active Record stores times in UTC and converts on read/write, which is
    # the correct default. Booking dates (check-in/check-out) are plain
    # dates with no time component and are unaffected by this setting.
    config.active_record.default_timezone = :utc

    # The admin surface is an English-only, server-rendered app.
    config.i18n.available_locales = [ :en ]
    config.i18n.default_locale = :en

    # Two-factor authentication for admin sign-in (architecture/13 section 6).
    # The code ships off. Set ADMIN_MFA_ENABLED=true on the host to require a
    # TOTP code after the password. Enrollment stays available while the flag
    # is off, so every admin can enroll before the switch is flipped.
    config.x.admin_mfa_enabled =
      ActiveModel::Type::Boolean.new.cast(ENV.fetch("ADMIN_MFA_ENABLED", false))
  end
end
