require "rails_helper"

# Appointment (Phase 1 Step 5): the patient-facing booking. Reservations are
# DERIVED from it — book!/reschedule!/cancel! are the only sanctioned write
# paths onto the reservations table (plan §6). book!/reschedule!/lifecycle
# behavior specs arrive with their slices; this file starts with the shape.
RSpec.describe Appointment, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  it "exposes exactly the booked | arrived | completed | cancelled | no_show statuses" do
    expect(Appointment.statuses.keys)
      .to contain_exactly("booked", "arrived", "completed", "cancelled", "no_show")
  end

  it "exposes exactly the staff | online sources" do
    expect(Appointment.sources.keys).to contain_exactly("staff", "online")
  end

  describe "database check constraint" do
    it "rejects a status outside the lifecycle (appointment_status_valid)" do
      patient, location = as_tenant(clinic_a) do
        [ create(:patient, tenant: clinic_a), create(:location, tenant: clinic_a) ]
      end

      as_tenant(clinic_a) do
        expect {
          ActiveRecord::Base.transaction(requires_new: true) do
            ActiveRecord::Base.connection.execute(<<~SQL)
              INSERT INTO appointments (tenant_id, patient_id, location_id, starts_at, ends_at, status, source, created_at, updated_at)
              VALUES (#{clinic_a.id}, #{patient.id}, #{location.id}, '2026-08-03 10:00Z', '2026-08-03 11:00Z', 'confirmed', 'staff', now(), now())
            SQL
          end
        }.to raise_error(ActiveRecord::StatementInvalid) { |e|
          expect(e.cause).to be_a(PG::CheckViolation)
          expect(e.message).to include("appointment_status_valid")
        }
      end
    end
  end
end
