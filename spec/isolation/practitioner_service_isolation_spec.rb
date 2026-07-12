require "rails_helper"

# practitioner_services (Phase 1 Step 3) — the override join between two
# tenant-owned rows, through the same per-table boundary checklist.
RSpec.describe "PractitionerService isolation", type: :model do
  it_behaves_like "a tenant-isolated table",
    table: :practitioner_services, model: PractitionerService do
    # The row references a user and a service — build both under the SAME
    # tenant explicitly, so creating the join row exercises both layers.
    let(:create_row) do
      ->(tenant) do
        as_tenant(tenant) do
          user = create(:user, tenant:, role: "practitioner")
          service = create(:service, tenant:)
          create(:practitioner_service, tenant:, user:, service:)
        end
      end
    end
  end

  it "create(:practitioner_service) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:practitioner_service) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
