require "rails_helper"

# Staff management (Phase 1 Step 1): deactivation, invitations, and the
# admin-only users surface.
RSpec.describe "Staff user management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def sign_in(email_address, password)
    post "/session", params: { email_address:, password: }
  end

  describe "deactivation enforcement" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end

    it "rejects a deactivated user's sign-in with the same generic alert as a wrong password" do
      as_tenant(clinic_a) { user.update!(deactivated_at: Time.current) }

      sign_in "staff@clinic-a.test", "pw-123456789"
      expect(response.headers["Location"]).to end_with("/session/new")
      expect(flash[:alert]).to eq("Try another email address or password."),
        "the alert must not leak that the account is deactivated"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a deactivated account must not reach the staff surface"
    end

    it "terminates a live session the moment its user is deactivated" do
      sign_in "staff@clinic-a.test", "pw-123456789"

      # Deactivate mid-session, keeping the session row alive on purpose —
      # resume_session itself must refuse it (belt and suspenders with
      # deactivation destroying sessions).
      as_tenant(clinic_a) { user.update!(deactivated_at: Time.current) }
      expect(as_tenant(clinic_a) { user.sessions.count }).to eq(1)

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a surviving session for a deactivated user must not keep working"
      expect(as_tenant(clinic_a) { user.sessions.count }).to eq(0),
        "the refused session must be destroyed, not just ignored"
    end
  end
end
