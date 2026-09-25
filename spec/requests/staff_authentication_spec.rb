require "rails_helper"

RSpec.describe "Staff authentication", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  describe "unauthenticated access" do
    it "redirects every protected staff page to sign-in (gate: no app. page reachable)" do
      [ "/", "/recovery_codes", "/totp_enrollment/new" ].each do |path|
        get path
        expect(response).to have_http_status(:redirect), "#{path} must not render unauthenticated"
        expect(response.headers["Location"]).to end_with("/session/new"), "#{path} must bounce to sign-in"
      end
    end
  end

  describe "password sign-in (user not yet TOTP-enrolled)" do
    before do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end

    it "signs in but is corralled into TOTP enrollment everywhere" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      follow_redirect!
      expect(response.headers["Location"]).to end_with("/totp_enrollment/new"),
        "an unenrolled staff user must be forced into enrollment before any page"
    end

    it "rejects a wrong password and stays unauthenticated" do
      sign_in "staff@clinic-a.test", "wrong-password"
      expect(response.headers["Location"]).to end_with("/session/new")

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a failed sign-in must not grant access to the staff surface"
    end
  end

  describe "TOTP enrollment" do
    before do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
      sign_in "staff@clinic-a.test", "pw-123456789"
    end

    it "confirms a valid code, persists the credential, and flips otp_required" do
      get "/totp_enrollment/new"
      secret = session[:pending_totp_secret]
      expect(secret).to be_present
      # QR ships as a data-URI <img>, never inline SVG (Brakeman/XSS posture).
      expect(response.body).to include("data:image/svg+xml;base64,")
      expect(response.body).not_to include("<svg")

      post "/totp_enrollment", params: { otp_code: ROTP::TOTP.new(secret).now }
      expect(response).to redirect_to("http://app.openvisit.ca/recovery_codes")

      user = as_tenant(clinic_a) { User.includes(:totp_credential).find_by!(email_address: "staff@clinic-a.test") }
      expect(user.otp_required).to be(true)
      expect(user.totp_credential.secret).to eq(secret)

      # Recovery codes are generated at enrollment and shown exactly once.
      follow_redirect!
      codes = Nokogiri::HTML(response.body).css("#recovery-codes li").map(&:text)
      expect(codes.length).to eq(10)
      expect(as_tenant(clinic_a) { user.recovery_codes.unused.count }).to eq(10)

      get "/recovery_codes"
      expect(response.body).not_to include(codes.first),
        "a reload must never show the plaintext codes again"
    end

    it "does not enroll on a wrong code" do
      get "/totp_enrollment/new"

      post "/totp_enrollment", params: { otp_code: "000000" }
      expect(response.headers["Location"]).to end_with("/totp_enrollment/new")

      user = as_tenant(clinic_a) { User.find_by!(email_address: "staff@clinic-a.test") }
      expect(user.otp_required).to be(false)
    end
  end

  describe "two-step sign-in (enrolled user)" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end
    let(:secret) { as_tenant(clinic_a) { user.totp_credential.secret } }

    it "requires the TOTP code after the password, then sees only own-tenant data" do
      create_patient!(clinic_a, first_name: "Alpha", last_name: "Staffsecret")
      create_patient!(clinic_b, first_name: "Bravo", last_name: "Staffsecret")

      sign_in "staff@clinic-a.test", "pw-123456789"
      expect(response.headers["Location"]).to end_with("/totp_challenge/new"),
        "the password alone must not authenticate an enrolled user"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "pending-TOTP state must not grant access"

      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
      expect(response).to redirect_to("http://app.openvisit.ca/")

      get "/patients"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Alpha Staffsecret")
      expect(response.body).not_to include("Bravo Staffsecret")
    end

    it "rejects a wrong TOTP code and stays unauthenticated" do
      sign_in "staff@clinic-a.test", "pw-123456789"

      post "/totp_challenge", params: { otp_code: "000000" }
      expect(response.headers["Location"]).to end_with("/totp_challenge/new")

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a failed TOTP challenge must not grant access"
    end

    it "signs out" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
      delete "/session"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new")
    end
  end

  describe "session timeouts (guide 8.2: 30 min idle / 12 h absolute)" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end
    let(:secret) { as_tenant(clinic_a) { user.totp_credential.secret } }

    before do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
    end

    def session_count = as_tenant(clinic_a) { user.sessions.count }

    it "stays signed in through active use well past 30 total minutes" do
      4.times do
        travel 20.minutes
        get "/"
        expect(response).to have_http_status(:ok),
          "activity every 20 minutes must keep the session alive (idle clock resets)"
      end
    end

    it "kills the session after a 31-minute gap and destroys the row" do
      travel 31.minutes
      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "an idle-expired session must not grant access"
      expect(session_count).to eq(0), "the expired session row must be destroyed, not left behind"
    end

    it "dies at 12 hours even under constant activity" do
      24.times do
        travel 29.minutes
        get "/"
      end
      # 24 × 29 min ≈ 11.6 h of touched activity; cross the absolute line.
      travel 29.minutes
      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "no amount of activity may extend a session past 12 hours"
      expect(session_count).to eq(0)
    end

    it "throttles the idle-clock touch so busy navigation isn't a write per request" do
      travel 2.minutes
      get "/"
      touched = as_tenant(clinic_a) { user.sessions.sole.updated_at }

      travel 30.seconds
      get "/"
      expect(as_tenant(clinic_a) { user.sessions.sole.updated_at }).to eq(touched),
        "a request within the ~1 minute throttle window must not rewrite updated_at"

      travel 2.minutes
      get "/"
      expect(as_tenant(clinic_a) { user.sessions.sole.updated_at }).to be > touched,
        "a request past the throttle window must advance the idle clock"
    end
  end

  describe "recovery codes as the second factor" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end
    let!(:codes) { as_tenant(clinic_a) { RecoveryCode.generate_set_for(user) } }

    it "accepts an unused recovery code exactly once" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: codes.first }
      expect(response).to redirect_to("http://app.openvisit.ca/")

      delete "/session"

      # The same code again: refused, still unauthenticated.
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: codes.first }
      expect(response.headers["Location"]).to end_with("/totp_challenge/new")

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a spent recovery code must not grant access"
    end

    it "warns when 3 or fewer codes remain" do
      as_tenant(clinic_a) { user.recovery_codes.unused.order(:id).limit(7).each { |c| c.update!(used_at: Time.current) } }

      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: codes.last }
      follow_redirect!
      expect(response.body).to include("recovery codes left")
    end

    it "regeneration invalidates the old set" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(as_tenant(clinic_a) { user.totp_credential.secret }).now }

      post "/recovery_codes"
      expect(response).to redirect_to("http://app.openvisit.ca/recovery_codes")
      follow_redirect!
      new_codes = Nokogiri::HTML(response.body).css("#recovery-codes li").map(&:text)
      expect(new_codes.length).to eq(10)
      expect(new_codes).not_to include(codes.first)

      delete "/session"

      # An old code no longer works…
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: codes.first }
      expect(response.headers["Location"]).to end_with("/totp_challenge/new")

      # …but a code from the new set does.
      post "/totp_challenge", params: { otp_code: new_codes.first }
      expect(response).to redirect_to("http://app.openvisit.ca/")
    end
  end
end
