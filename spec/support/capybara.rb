# System-spec driver: Playwright (via capybara-playwright-driver), replacing
# Selenium (Step 6.5). The browser runs locally in whatever environment runs
# the suite — dev container and CI are the same code path, and *.lvh.me's
# public 127.0.0.1 DNS is correct everywhere. Subdomains still matter:
# staff specs hit app.lvh.me, public specs hit clinic-*.lvh.me, mirroring
# production's *.openvisit.ca.
require "capybara/rspec"
require "capybara/playwright"

Capybara.server = :puma, { Silent: true }
Capybara.server_host = "0.0.0.0"
Capybara.server_port = ENV.fetch("CAPYBARA_SERVER_PORT", 45678).to_i
Capybara.default_max_wait_time = 5
# Where failure screenshots land. rspec-rails defaults to tmp/capybara, but
# CI's failure-artifact upload watches tmp/screenshots — keep them aligned
# (mismatch found by the Step 6.5 deliberate-failure drill; it predates the
# Playwright swap).
Capybara.save_path = "tmp/screenshots"

Capybara.register_driver :openvisit_playwright do |app|
  Capybara::Playwright::Driver.new(
    app,
    # Same pin as bin/setup_playwright — an unpinned `npx playwright` could
    # resolve a different version than the Ruby client speaks.
    playwright_cli_executable_path: "npx playwright@#{Playwright::COMPATIBLE_PLAYWRIGHT_VERSION}",
    browser_type: :chromium,
    headless: true,
    viewport: { width: 1400, height: 1400 }
  )
end

module SystemUrlHelpers
  # Absolute URLs because host varies per surface within one spec file;
  # Capybara.app_host would pin a single host.
  def staff_url(path = "/")
    "http://app.lvh.me:#{Capybara.server_port}#{path}"
  end

  def clinic_url(subdomain, path = "/")
    "http://#{subdomain}.lvh.me:#{Capybara.server_port}#{path}"
  end
end

RSpec.configure do |config|
  config.include SystemUrlHelpers, type: :system

  config.before(:each, type: :system) do
    driven_by :openvisit_playwright
  end
end
