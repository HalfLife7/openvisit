require "rails_helper"

# resources (Phase 1 Step 4) through the per-table boundary checklist.
RSpec.describe "Resource isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :resources, model: Resource do
    # A practitioner resource references a user — build it under the SAME
    # tenant explicitly, so creating the row exercises both layers.
    let(:create_row) do
      ->(tenant) do
        as_tenant(tenant) do
          user = create(:user, tenant:, role: "practitioner")
          create(:resource, tenant:, user:)
        end
      end
    end
  end

  it "create(:resource) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:resource) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
