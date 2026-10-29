require "rails_helper"

# Audit actors (Phase 2 guide-level decision, settled in Step 1): "User" for
# signed-in staff, "System" for events no person caused — operator tasks
# first (tenants:bootstrap), later the hold-expiry sweeper and email webhook.
RSpec.describe Audit, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  it "records the System actor as actor_type System, actor_id 0" do
    entry = as_tenant(clinic_a) do
      Audit.record(actor: Audit::SYSTEM, action: "tenant.bootstrapped", subject: clinic_a)
    end

    expect(entry).to have_attributes(actor_type: "System", actor_id: 0,
                                     subject_type: "Tenant", subject_id: clinic_a.id,
                                     tenant_id: clinic_a.id)
  end

  it "still records a staff member by class and id" do
    user = as_tenant(clinic_a) { create(:user) }
    entry = as_tenant(clinic_a) { Audit.record(actor: user, action: "spec.event") }

    expect(entry).to have_attributes(actor_type: "User", actor_id: user.id)
  end
end
