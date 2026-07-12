require "rails_helper"

# patients is the first real PHI table (Phase 1 Step 2) — through the same
# per-table boundary checklist as every tenant-owned table. Load-bearing:
# never weakened or skipped.
RSpec.describe "Patient isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :patients, model: Patient do
    let(:create_row) { ->(tenant) { as_tenant(tenant) { create(:patient, tenant:) } } }
  end

  # Factory discipline: a tenant-owned factory must never invent a tenant
  # silently — no tenant anywhere means RAISE.
  it "create(:patient) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:patient) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
