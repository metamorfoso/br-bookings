source "https://rubygems.org"

# Bundle edge Rails instead: gem "rails", github: "rails/rails", branch: "main"
gem "rails", "~> 8.1.4"
# The modern asset pipeline for Rails [https://github.com/rails/propshaft]
gem "propshaft"
# Use postgresql as the database for Active Record
gem "pg", "~> 1.1"
# Use the Puma web server [https://github.com/puma/puma]
gem "puma", ">= 5.0"
# Use Active Model has_secure_password [https://guides.rubyonrails.org/active_model_basics.html#securepassword]
gem "bcrypt", "~> 3.1.7"

# Booking state machine (architecture/03-stack.md §4.6)
gem "aasm", "~> 6.0"

# Public booking flow: server-rendered HTML over the wire
# (architecture/09-public-booking-flow-plan.md §6)
gem "turbo-rails"
gem "stimulus-rails"
gem "importmap-rails"

# Versions SQL functions and triggers as Rails migrations (architecture/03-stack.md §4.3)
gem "fx", "~> 0.12"

# Lodge-scoped advisory lock around the availability check and the bed
# assignment write (architecture/01-domain-model.md §4.5)
gem "with_advisory_lock", "~> 7.6"

# Transactional email delivery through Amazon SES
# (architecture/03-stack.md §4.8). `aws-actionmailer-ses` supplies the
# `:ses_v2` delivery method; `aws-sdk-rails` loads credentials and routes
# SDK logging through Rails.
gem "aws-sdk-rails", "~> 5"
gem "aws-actionmailer-ses", "~> 1"

# Windows does not include zoneinfo files, so bundle the tzinfo-data gem
gem "tzinfo-data", platforms: %i[ windows jruby ]

# Use the database-backed adapters for Rails.cache and Active Job
gem "solid_cache"
gem "solid_queue"

# Reduces boot times through caching; required in config/boot.rb
gem "bootsnap", require: false

# Deploy this application anywhere as a Docker container [https://kamal-deploy.org]
gem "kamal", require: false

# Add HTTP asset caching/compression and X-Sendfile acceleration to Puma [https://github.com/basecamp/thruster/]
gem "thruster", require: false

# Use Active Storage variants [https://guides.rubyonrails.org/active_storage_overview.html#transforming-images]
gem "image_processing", "~> 1.2"

group :development, :test do
  # See https://guides.rubyonrails.org/debugging_rails_applications.html#debugging-with-the-debug-gem
  gem "debug", platforms: %i[ mri windows ], require: "debug/prelude"

  # Audits gems for known security defects (use config/bundler-audit.yml to ignore issues)
  gem "bundler-audit", require: false

  # Static analysis for security vulnerabilities [https://brakemanscanner.org/]
  gem "brakeman", require: false

  # Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
  gem "rubocop-rails-omakase", require: false

  # Local env vars from .env (e.g. MEMBER_BOOKING_CREDENTIAL).
  # .env is gitignored; see .gitignore "Ignore all environment files".
  gem "dotenv", require: "dotenv/load"
end

group :development do
  # Use console on exceptions pages [https://github.com/rails/web-console]
  gem "web-console"
end

group :test do
  # Use system testing [https://guides.rubyonrails.org/testing.html#system-testing]
  gem "capybara"
  gem "cuprite"
  gem "selenium-webdriver"
end

gem "stripe", "~> 21.1"
