require "rails_helper"

# appointments (Phase 1 Step 5) through the per-table boundary checklist.
RSpec.describe "Appointment isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :appointments, model: Appointment do
    # patient + location chain, all same-tenant, all explicit.
    let(:create_row) do
      ->(tenant) do
        as_tenant(tenant) do
          patient  = create(:patient, tenant:)
          location = create(:location, tenant:)
          create(:appointment, tenant:, patient:, location:)
        end
      end
    end
  end

  it "create(:appointment) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:appointment) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
