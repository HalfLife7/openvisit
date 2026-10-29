require "rails_helper"
require "open3"

# production.rb only loads under RAILS_ENV=production, so these specs boot it
# in a child process (keyless, as the Docker image build does) and push
# requests through the real middleware stack — no server, no database.
RSpec.describe "Production config" do
  PROBE = <<~RUBY
    require "json"
    # This process has no database, so /up's login check (Phase 2 Step 1)
    # would answer 503. These probes test the middleware (HSTS, no redirect
    # on /up), so here alone the check reports a safe login. The check itself
    # runs against the real test database in spec/requests/health_spec.rb and
    # spec/models/database_role_check_spec.rb. (Developer decision, 2026-10-29.)
    DatabaseRoleCheck.define_singleton_method(:problems) { |*| [] }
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

  # Which login production holds (Phase 2 Step 1, decision 1): the runtime
  # role unless bin/docker-entrypoint's migration step asks for the owner.
  # Only the configuration is read; nothing connects.
  describe "database login" do
    LOGIN_PROBE = <<~RUBY
      require "json"
      config = ActiveRecord::Base.configurations.configs_for(env_name: "production", name: "primary")
      puts JSON.dump(config.configuration_hash.slice(:username, :password).transform_keys(&:to_s))
    RUBY

    def runtime_env = { "OPENVISIT_RUNTIME_DB_USER" => "openvisit_runtime",
                        "OPENVISIT_RUNTIME_DB_PASSWORD" => "runtime-secret" }
    def owner_env   = { "OPENVISIT_OWNER_DB_USER" => "openvisit_owner",
                        "OPENVISIT_OWNER_DB_PASSWORD" => "owner-secret" }

    def production_login(env)
      # Every variable starts unset, so nothing leaks in from this process —
      # including CI's DATABASE_URL, which Rails would merge over database.yml's
      # credentials (production never sets it). DB_HOST is set on purpose: it
      # turns on the dev runtime credentials in database.yml's default block,
      # which production must never inherit.
      base = { "RAILS_ENV" => "production", "SECRET_KEY_BASE_DUMMY" => "1", "DB_HOST" => "db.invalid",
               "DATABASE_URL" => nil, "OPENVISIT_DB_ROLE" => nil }
      base.merge!((runtime_env.keys + owner_env.keys).index_with(nil))
      out, err, status = Open3.capture3(base.merge(env), "bin/rails", "runner", LOGIN_PROBE, chdir: Rails.root.to_s)
      raise "production boot failed:\n#{err}" unless status.success?
      JSON.parse(out.lines.last)
    end

    it "serves as the runtime login" do
      expect(production_login(runtime_env.merge(owner_env)))
        .to eq("username" => "openvisit_runtime", "password" => "runtime-secret")
    end

    it "migrates as the owner login when the entrypoint asks for it" do
      expect(production_login(runtime_env.merge(owner_env, "OPENVISIT_DB_ROLE" => "owner")))
        .to eq("username" => "openvisit_owner", "password" => "owner-secret")
    end

    # The entrypoint unsets the owner credentials before exec-ing the server:
    # a process still asking for the owner then has no login at all, rather
    # than falling back to the runtime one or the dev defaults.
    it "fails closed when the owner is asked for but its credentials are gone" do
      expect(production_login(runtime_env.merge("OPENVISIT_DB_ROLE" => "owner")))
        .to eq("username" => nil, "password" => nil)
    end
  end
end
