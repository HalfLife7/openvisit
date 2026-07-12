require "rails_helper"

# appointment_line_items (Phase 1 Step 5) through the per-table boundary
# checklist. The deepest create_row chain yet — patient + location +
# appointment + service, all same-tenant, all explicit.
RSpec.describe "AppointmentLineItem isolation", type: :model do
  it_behaves_like "a tenant-isolated table", table: :appointment_line_items, model: AppointmentLineItem do
    let(:create_row) do
      ->(tenant) do
        as_tenant(tenant) do
          patient     = create(:patient, tenant:)
          location    = create(:location, tenant:)
          appointment = create(:appointment, tenant:, patient:, location:)
          service     = create(:service, tenant:)
          create(:appointment_line_item, tenant:, appointment:, service:)
        end
      end
    end
  end

  it "create(:appointment_line_item) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:appointment_line_item) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
