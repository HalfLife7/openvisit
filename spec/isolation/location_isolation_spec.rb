require "rails_helper"

# locations is the first Phase 1 tenant-owned table — and the first through
# the shared per-table checklist. Load-bearing: never weakened or skipped.
RSpec.describe "Location isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :locations, model: Location do
    let(:create_row) { ->(tenant) { as_tenant(tenant) { create(:location, tenant:) } } }
  end

  # Factory discipline (same net as :patient and :user): a tenant-owned factory
  # must never invent a tenant silently — no tenant anywhere means RAISE.
  it "create(:location) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:location) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
