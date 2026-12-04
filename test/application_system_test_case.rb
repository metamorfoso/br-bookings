require "test_helper"
require "capybara/cuprite"

# Real-browser tests for the public booking flow. These run through Turbo
# and Stimulus, so they catch navigation and frame regressions that the
# request-level integration tests cannot see.
class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  driven_by :cuprite, screen_size: [ 1400, 1400 ],
            options: { js_errors: true, process_timeout: 30 }

  Capybara.default_max_wait_time = 5
end
