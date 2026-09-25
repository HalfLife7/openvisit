require "rails_helper"
require "open3"

# production.rb only loads under RAILS_ENV=production, so these specs boot it
# in a child process (keyless, as the Docker image build does) and push
# requests through the real middleware stack — no server, no database.
RSpec.describe "Production config" do
  PROBE = <<~RUBY
    require "json"
    app = Rails.application
    https = Rack::MockRequest.new(app).get("https://openvisit.ca/up")
    http  = Rack::MockRequest.new(app).get("http://openvisit.ca/up")
    puts JSON.dump(
      "https_status" => https.status,
      "hsts" => https.headers["strict-transport-security"],
      "http_status" => http.status,
      "mailer_url_options" => ActionMailer::Base.default_url_options
    )
  RUBY

  def self.probe
    @probe ||= begin
      env = { "RAILS_ENV" => "production", "SECRET_KEY_BASE_DUMMY" => "1" }
      out, err, status = Open3.capture3(env, "bin/rails", "runner", PROBE, chdir: Rails.root.to_s)
      raise "production boot failed:\n#{err}" unless status.success?
      JSON.parse(out.lines.last)
    end
  end

  let(:probe) { self.class.probe }

  it "sends HSTS on HTTPS responses" do
    expect(probe["https_status"]).to eq(200)
    expect(probe["hsts"]).to match(/max-age=\d+/)
  end

  # Wildcard DNS points every *.openvisit.ca at the droplet, but kamal-proxy
  # only holds certificates for the hosts in deploy.yml. includeSubDomains
  # would make browsers hard-fail every other subdomain for the header's
  # lifetime (2 years), with no way to retract it.
  it "does not extend HSTS to subdomains until wildcard TLS exists" do
    expect(probe["hsts"]).not_to include("includeSubDomains")
  end

  # kamal's health check reaches the container over plain HTTP; a redirect
  # would fail the deploy.
  it "serves the plain-HTTP /up health check without redirecting" do
    expect(probe["http_status"]).to eq(200)
  end

  # Mailer links (password reset) must land on the staff portal over HTTPS.
  it "builds mailer links on the production staff host" do
    expect(probe["mailer_url_options"]).to include("host" => "app.openvisit.ca", "protocol" => "https")
  end
end
