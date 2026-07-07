# System-spec driver for both environments:
#
# - Dev container: SELENIUM_HOST is set (devcontainer.json) → drive the
#   selenium sidecar container remotely. The browser runs THERE, so
#   *.lvh.me (public DNS: 127.0.0.1) would point Chrome at itself; a
#   host-resolver rule maps the whole wildcard to the `rails-app` compose
#   service, which Docker DNS resolves to this container.
# - CI: no SELENIUM_HOST → local headless Chrome on the runner, where
#   *.lvh.me's 127.0.0.1 is exactly right.
#
# Subdomains matter here: staff specs hit app.lvh.me, public specs hit
# clinic-*.lvh.me, mirroring production's *.openvisit.ca.
require "capybara/rspec"

Capybara.server = :puma, { Silent: true }
Capybara.server_host = "0.0.0.0"
Capybara.server_port = ENV.fetch("CAPYBARA_SERVER_PORT", 45678).to_i
Capybara.default_max_wait_time = 5

Capybara.register_driver :openvisit_chrome do |app|
  options = Selenium::WebDriver::Chrome::Options.new
  options.add_argument("--headless=new")
  options.add_argument("--no-sandbox")
  options.add_argument("--disable-dev-shm-usage")
  options.add_argument("--window-size=1400,1400")

  if (selenium_host = ENV["SELENIUM_HOST"])
    options.add_argument("--host-resolver-rules=MAP *.lvh.me rails-app")
    Capybara::Selenium::Driver.new(app, browser: :remote, url: "http://#{selenium_host}:4444", options: options)
  else
    Capybara::Selenium::Driver.new(app, browser: :chrome, options: options)
  end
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
    driven_by :openvisit_chrome
  end
end
