require "rails_helper"

# services (Phase 1 Step 3) — through the same per-table boundary checklist
# as every tenant-owned table. Load-bearing: never weakened or skipped.
RSpec.describe "Service isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :services, model: Service do
    let(:create_row) { ->(tenant) { as_tenant(tenant) { create(:service, tenant:) } } }
  end

  # Factory discipline: a tenant-owned factory must never invent a tenant
  # silently — no tenant anywhere means RAISE.
  it "create(:service) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:service) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
