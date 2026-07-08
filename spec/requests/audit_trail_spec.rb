require "rails_helper"

# The first real audit events (guide 8.1): the authentication flows write
# the trail. Every assertion reads audit_entries under explicit tenant
# context — it's an RLS'd table like any other.
RSpec.describe "Audit trail for authentication", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }

  before { host! "app.openvisit.ca" }

  def sign_in(email_address, password)
    post "/session", params: { email_address:, password: }
  end

  def audit_actions
    as_tenant(clinic_a) { AuditEntry.order(:id).pluck(:action) }
  end

  describe "password-only sign-in (unenrolled user)" do
    before do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end

    it "records login.succeeded with second_factor none" do
      sign_in "staff@clinic-a.test", "pw-123456789"

      entry = as_tenant(clinic_a) { AuditEntry.find_by!(action: "login.succeeded") }
      expect(entry.actor_type).to eq("User")
      expect(entry.metadata).to eq("second_factor" => "none")
      expect(entry.occurred_at).to be_present
    end

    it "records nothing on a failed password" do
      sign_in "staff@clinic-a.test", "wrong-password"
      expect(audit_actions).to be_empty
    end
  end

  describe "two-step sign-in (enrolled user)" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end
    let(:secret) { as_tenant(clinic_a) { user.totp_credential.secret } }

    it "records login.succeeded with second_factor totp" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }

      entry = as_tenant(clinic_a) { AuditEntry.find_by!(action: "login.succeeded") }
      expect(entry.actor_id).to eq(user.id)
      expect(entry.metadata).to eq("second_factor" => "totp")
      expect(audit_actions).to eq([ "login.succeeded" ])
    end

    it "records login.failed_totp on a wrong code and nothing else" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: "000000" }

      expect(audit_actions).to eq([ "login.failed_totp" ])
    end

    it "records recovery_code.used alongside login.succeeded" do
      codes = as_tenant(clinic_a) { RecoveryCode.generate_set_for(user) }

      sign_in "staff@clinic-a.test", "pw-123456789"
      post "/totp_challenge", params: { otp_code: codes.first }

      expect(audit_actions).to eq([ "login.succeeded", "recovery_code.used" ])
      used = as_tenant(clinic_a) { AuditEntry.find_by!(action: "recovery_code.used") }
      expect(used.metadata).to eq("codes_left" => 9)
      succeeded = as_tenant(clinic_a) { AuditEntry.find_by!(action: "login.succeeded") }
      expect(succeeded.metadata).to eq("second_factor" => "recovery_code")
    end
  end
end
