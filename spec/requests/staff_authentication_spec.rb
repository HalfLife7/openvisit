require "rails_helper"

RSpec.describe "Staff authentication", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def sign_in(email_address, password)
    post "/session", params: { email_address:, password: }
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

      post "/totp_enrollment", params: { otp_code: ROTP::TOTP.new(secret).now }
      expect(response).to redirect_to("http://app.openvisit.ca/")

      user = as_tenant(clinic_a) { User.includes(:totp_credential).find_by!(email_address: "staff@clinic-a.test") }
      expect(user.otp_required).to be(true)
      expect(user.totp_credential.secret).to eq(secret)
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
      create_note!(clinic_a, content: "alpha-staff-secret")
      create_note!(clinic_b, content: "bravo-staff-secret")

      sign_in "staff@clinic-a.test", "pw-123456789"
      expect(response.headers["Location"]).to end_with("/totp_challenge/new"),
        "the password alone must not authenticate an enrolled user"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "pending-TOTP state must not grant access"

      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
      expect(response).to redirect_to("http://app.openvisit.ca/")

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("alpha-staff-secret")
      expect(response.body).not_to include("bravo-staff-secret")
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
end
