require "rails_helper"

# reservations (Phase 1 Step 4) through the per-table boundary checklist.
RSpec.describe "Reservation isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :reservations, model: Reservation do
    # The row sits at the end of a user → resource chain — build the whole
    # chain under the SAME tenant explicitly, all layers exercised.
    let(:create_row) do
      ->(tenant) do
        as_tenant(tenant) do
          user = create(:user, tenant:, role: "practitioner")
          resource = create(:resource, tenant:, user:)
          create(:reservation, tenant:, resource:)
        end
      end
    end
  end

  it "create(:reservation) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:reservation) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
