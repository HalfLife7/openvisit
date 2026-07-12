require "rails_helper"

# Appointment (Phase 1 Step 5): the patient-facing booking. Reservations are
# DERIVED from it — book!/reschedule!/cancel! are the only sanctioned write
# paths onto the reservations table (plan §6). book!/reschedule!/lifecycle
# behavior specs arrive with their slices; this file starts with the shape.
RSpec.describe Appointment, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  let(:practitioner) { as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "practitioner") } }
  let(:resource) { as_tenant(clinic_a) { create(:resource, tenant: clinic_a, user: practitioner) } }
  let(:patient)  { as_tenant(clinic_a) { create(:patient, tenant: clinic_a) } }
  let(:location) { as_tenant(clinic_a) { create(:location, tenant: clinic_a) } }
  let(:service) do
    as_tenant(clinic_a) do
      create(:service, tenant: clinic_a, duration_minutes: 60, price_cents: 10_000, buffer_minutes: 15)
    end
  end

  # All times on one arbitrary UTC day, same convention as the overlap suite.
  def at(hour, min = 0) = Time.utc(2026, 8, 3, hour, min)

  def book!(starts_at:, **overrides)
    Appointment.book!(patient:, practitioner:, service:, location:, starts_at:, **overrides)
  end

  # A conflicting statement aborts the enclosing transaction — savepoint every
  # expected failure so the spec transaction survives (Step 4 gotcha).
  def expect_conflict(&block)
    expect {
      ActiveRecord::Base.transaction(requires_new: true, &block)
    }.to raise_error(Appointment::Conflict, /conflicts with an existing booking/)
  end

  # Materialize the lazy chain OUTSIDE the expected-failure savepoints —
  # created inside one, a rollback clears the in-memory ids (Step 4 gotcha).
  before { [ resource, patient, location, service ] }

  describe ".book!" do
    it "books the appointment with a snapshot line item and a buffered reservation" do
      appointment = as_tenant(clinic_a) { book!(starts_at: at(10)) }

      expect(appointment).to be_persisted
      expect(appointment).to be_booked
      expect(appointment).to be_staff
      expect(appointment.starts_at).to eq(at(10))
      expect(appointment.ends_at).to eq(at(11))

      as_tenant(clinic_a) do
        line_item = appointment.line_items.sole
        expect(line_item.service).to eq(service)
        expect(line_item.duration_minutes).to eq(60)
        expect(line_item.price_cents).to eq(10_000)
        expect(line_item.position).to eq(0)

        # The reservation spans service time + buffer — the constraint must
        # SEE buffers or manual booking can silently book inside them.
        reservation = appointment.reservations.sole
        expect(reservation.resource).to eq(resource)
        expect(reservation).to be_booked
        expect(reservation.starts_at).to eq(at(10))
        expect(reservation.ends_at).to eq(at(11, 15))

        expect(appointment.practitioner).to eq(practitioner)
      end
    end

    it "honors a practitioner override in the snapshot at booking time" do
      as_tenant(clinic_a) do
        create(:practitioner_service, tenant: clinic_a, user: practitioner, service:,
          duration_minutes: 45, price_cents: 7_500)

        appointment = book!(starts_at: at(10))

        line_item = appointment.line_items.sole
        expect(line_item.duration_minutes).to eq(45)
        expect(line_item.price_cents).to eq(7_500)
        expect(appointment.ends_at).to eq(at(10, 45))
        expect(appointment.reservations.sole.ends_at).to eq(at(11)) # 45 min + 15 buffer
      end
    end

    it "never re-reads the service after booking — later changes leave the snapshot alone" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))

        service.update!(duration_minutes: 90, price_cents: 20_000)
        create(:practitioner_service, tenant: clinic_a, user: practitioner, service:,
          duration_minutes: 30, price_cents: 2_500)

        line_item = appointment.line_items.sole.reload
        expect(line_item.duration_minutes).to eq(60)
        expect(line_item.price_cents).to eq(10_000)
        expect(appointment.reload.ends_at).to eq(at(11))
      end
    end

    it "rejects a booking inside the buffer, accepts one after it" do
      as_tenant(clinic_a) do
        book!(starts_at: at(10)) # holds 10:00–11:15 on the resource

        expect_conflict { book!(starts_at: at(11)) }

        after_buffer = book!(starts_at: at(11, 15))
        expect(after_buffer).to be_persisted
      end
    end

    it "persists nothing when the reservation conflicts — the whole booking rolls back" do
      as_tenant(clinic_a) do
        book!(starts_at: at(10))
        counts = -> { [ Appointment.count, AppointmentLineItem.count, Reservation.count ] }
        before_counts = counts.call

        expect_conflict { book!(starts_at: at(10, 30)) }

        expect(counts.call).to eq(before_counts)
      end
    end

    it "refuses a practitioner without an active bookable resource" do
      as_tenant(clinic_a) do
        unbookable = create(:user, tenant: clinic_a, role: "practitioner")
        expect {
          Appointment.book!(patient:, practitioner: unbookable, service:, location:, starts_at: at(10))
        }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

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
