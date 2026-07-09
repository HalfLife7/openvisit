require "rails_helper"

# Admin 2FA reset (guide 7.3, delivered in Step 8): admin-only, always
# audited, tenant-bounded.
RSpec.describe "Admin two-factor reset", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  let!(:target) do
    as_tenant(clinic_a) do
      create(:user, :with_totp, email_address: "target@clinic-a.test").tap do |user|
        RecoveryCode.generate_set_for(user)
      end
    end
  end

  before { host! "app.openvisit.ca" }

  def sign_in_with_totp(user)
    secret = as_tenant(user.tenant) { user.totp_credential.secret }
    post "/session", params: { email_address: user.email_address, password: "correct-horse-battery" }
    post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
  end

  context "as an admin of the same tenant" do
    let!(:admin) do
      as_tenant(clinic_a) { create(:user, :with_totp, role: "admin", email_address: "admin@clinic-a.test") }
    end

    before { sign_in_with_totp(admin) }

    it "wipes the second factor, terminates sessions, and audits the reset" do
      post "/users/#{target.id}/two_factor_reset"
      expect(response).to redirect_to("http://app.openvisit.ca/")

      as_tenant(clinic_a) do
        reloaded = User.find(target.id)
        expect(reloaded.otp_required).to be(false)
        expect(reloaded.totp_credential).to be_nil
        expect(reloaded.recovery_codes.count).to eq(0)
        expect(reloaded.sessions.count).to eq(0)

        entry = AuditEntry.find_by!(action: "two_factor.admin_reset")
        expect(entry.actor_id).to eq(admin.id)
        expect(entry.subject_type).to eq("User")
        expect(entry.subject_id).to eq(target.id)
      end
    end

    it "404s on a user id from another tenant and audits nothing" do
      other = as_tenant(clinic_b) { create(:user, email_address: "staff@clinic-b.test") }

      post "/users/#{other.id}/two_factor_reset"
      expect(response).to have_http_status(:not_found)

      as_tenant(clinic_a) do
        expect(AuditEntry.where(action: "two_factor.admin_reset")).to be_empty
      end
      as_tenant(clinic_b) do
        expect(AuditEntry.where(action: "two_factor.admin_reset")).to be_empty
        expect(User.find(other.id).otp_required).to eq(other.otp_required)
      end
    end
  end

  context "as a non-admin" do
    let!(:reception) do
      as_tenant(clinic_a) { create(:user, :with_totp, role: "reception", email_address: "reception@clinic-a.test") }
    end

    before { sign_in_with_totp(reception) }

    it "is forbidden, changes nothing, and audits nothing" do
      post "/users/#{target.id}/two_factor_reset"
      expect(response).to have_http_status(:forbidden)

      as_tenant(clinic_a) do
        expect(User.find(target.id).otp_required).to be(true)
        expect(AuditEntry.where(action: "two_factor.admin_reset")).to be_empty
      end
    end
  end
end
