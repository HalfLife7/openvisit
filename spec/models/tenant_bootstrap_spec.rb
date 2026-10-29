require "rails_helper"

# The sanctioned way a clinic and its first admin come into being in a
# deployed environment (Phase 2 Step 1): no console session, no password
# ever handled — the admin gets the normal one-time invitation link.
RSpec.describe TenantBootstrap, type: :model do
  def bootstrap(subdomain: "clinic-c", name: "Clinic C", admin_email: "owner@clinic-c.test")
    described_class.call(subdomain:, name:, admin_email:)
  end

  def user_count = ActsAsTenant.without_tenant { User.count }

  # Tenants and users have no RLS (platform table / the users exemption), so
  # both counts see every row regardless of the tenant setting.
  def expect_nothing_left_behind(error)
    expect {
      expect { yield }.to raise_error(error)
    }.not_to change { [ Tenant.count, user_count ] }
  end

  describe "a new clinic" do
    let!(:result) { bootstrap }
    let(:tenant) { result.tenant }
    let(:admin) { result.admin }

    it "creates the tenant" do
      expect(tenant).to be_persisted
      expect(tenant).to have_attributes(subdomain: "clinic-c", name: "Clinic C")
    end

    it "creates its first admin with a pending invitation" do
      expect(admin).to be_persisted
      expect(admin).to have_attributes(tenant_id: tenant.id, role: "admin", email_address: "owner@clinic-c.test")
      expect(admin).to be_invitation_pending
      expect(admin).to be_active
    end

    it "audits both events as the System actor, inside the new clinic" do
      entries = as_tenant(tenant) { AuditEntry.order(:id).to_a }

      expect(entries.map(&:action)).to eq(%w[tenant.bootstrapped user.invited])
      expect(entries).to all(have_attributes(actor_type: "System", actor_id: 0, tenant_id: tenant.id))
      expect(entries.first).to have_attributes(subject_type: "Tenant", subject_id: tenant.id)
      expect(entries.last).to have_attributes(subject_type: "User", subject_id: admin.id,
                                              metadata: { "role" => "admin" })
    end

    it "returns a one-time invitation link on the staff host that finds the admin" do
      uri = URI(result.invitation_url)
      expect(uri.host).to eq(ActionMailer::Base.default_url_options.fetch(:host))

      token = uri.path[%r{\A/invitations/([^/]+)/edit\z}, 1]
      expect(token).to be_present
      found = ActsAsTenant.without_tenant { User.find_by_token_for(:invitation, token) }
      expect(found).to eq(admin)
    end

    it "never makes the admin's password knowable: only the invitation gets them in" do
      expect(admin.authenticate("")).to be(false)
      expect(admin.password_digest).to be_present
    end
  end

  it "normalizes the admin's address" do
    expect(bootstrap(admin_email: "  Owner@Clinic-C.TEST ").admin.email_address).to eq("owner@clinic-c.test")
  end

  describe "refusals" do
    it "refuses a reserved subdomain and leaves nothing behind" do
      expect_nothing_left_behind(ActiveRecord::RecordInvalid) { bootstrap(subdomain: "app") }
    end

    it "refuses a subdomain another clinic already has and leaves nothing behind" do
      expect_nothing_left_behind(ActiveRecord::RecordInvalid) { bootstrap(subdomain: "clinic-a") }
    end

    # The admin is created after the tenant: a failure there must roll the
    # tenant back too, or a half-made clinic with no way in is left over.
    it "rolls the tenant back when the admin cannot be created" do
      expect_nothing_left_behind(ActiveRecord::RecordInvalid) { bootstrap(admin_email: "") }
    end

    # Staff sign-in is authenticate_by across tenants (users is the RLS
    # exemption), so the same address at two clinics would be ambiguous.
    it "refuses an address that already has a staff account at another clinic" do
      as_tenant(tenants(:clinic_a)) { create(:user, email_address: "shared@example.com") }

      expect_nothing_left_behind(TenantBootstrap::Error) { bootstrap(admin_email: " Shared@Example.com") }
    end
  end
end
