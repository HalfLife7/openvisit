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

  describe "#reschedule!" do
    it "moves the appointment and its reservation together, buffer intact" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))

        appointment.reschedule!(at(13))

        expect(appointment.reload.starts_at).to eq(at(13))
        expect(appointment.ends_at).to eq(at(14))
        reservation = appointment.reservations.sole
        expect(reservation.starts_at).to eq(at(13))
        expect(reservation.ends_at).to eq(at(14, 15))
      end
    end

    it "derives duration and buffer from the existing rows, not the service — time snapshots too" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))
        service.update!(duration_minutes: 30, buffer_minutes: 0)

        appointment.reschedule!(at(13))

        expect(appointment.reload.ends_at).to eq(at(14))              # still 60 min
        expect(appointment.reservations.sole.ends_at).to eq(at(14, 15)) # still 15 min buffer
      end
    end

    it "reschedules onto a range overlapping itself — the constraint ignores self on UPDATE" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))

        appointment.reschedule!(at(10, 30))

        expect(appointment.reload.starts_at).to eq(at(10, 30))
        expect(appointment.reservations.sole.ends_at).to eq(at(11, 45))
      end
    end

    it "leaves the times untouched when the new slot conflicts" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))
        book!(starts_at: at(13))

        expect_conflict { appointment.reschedule!(at(13)) }

        expect(appointment.reload.starts_at).to eq(at(10))
        expect(appointment.ends_at).to eq(at(11))
        reservation = appointment.reservations.sole
        expect(reservation.starts_at).to eq(at(10))
        expect(reservation.ends_at).to eq(at(11, 15))
      end
    end

    it "shifts every reservation by the same delta, each keeping its own buffer" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10)) # reservation 10:00–11:15 (15 min buffer)
        second_practitioner = create(:user, tenant: clinic_a, role: "practitioner")
        second_resource = create(:resource, tenant: clinic_a, user: second_practitioner)
        Reservation.derive do
          # A second resource held for the same appointment, bufferless — the
          # multi-resource shape Phase 4 rooms/equipment will use.
          appointment.reservations.create!(resource: second_resource, starts_at: at(10), ends_at: at(11))
        end

        appointment.reschedule!(at(13))

        first, second = appointment.reservations.order(:id)
        expect(first.starts_at).to eq(at(13))
        expect(first.ends_at).to eq(at(14, 15))
        expect(second.starts_at).to eq(at(13))
        expect(second.ends_at).to eq(at(14))
      end
    end

    it "reschedules an arrived appointment but refuses terminal states" do
      as_tenant(clinic_a) do
        arrived = book!(starts_at: at(10))
        arrived.transition_to!("arrived")
        arrived.reschedule!(at(13))
        expect(arrived.reload.starts_at).to eq(at(13))

        cancelled = book!(starts_at: at(16))
        cancelled.cancel!
        expect { cancelled.reschedule!(at(18)) }
          .to raise_error(Appointment::InvalidTransition, /cannot reschedule a cancelled/)
      end
    end
  end

  describe "#transition_to!" do
    # How to legally reach each from-state, starting from booked.
    SETUP_PATH = {
      "booked" => [], "arrived" => %w[arrived], "completed" => %w[completed],
      "cancelled" => %w[cancelled], "no_show" => %w[no_show]
    }.freeze

    ALLOWED = {
      "booked"  => %w[arrived completed cancelled no_show],
      "arrived" => %w[completed cancelled]
    }.freeze

    it "permits exactly the decision-record transitions and refuses everything else" do
      as_tenant(clinic_a) do
        slot = 0
        statuses = Appointment.statuses.keys
        statuses.each do |from|
          statuses.each do |to|
            next if from == to

            # Each pair gets its own appointment in its own slot — 2-hour
            # spacing keeps the 75-minute reservations from ever colliding.
            appointment = book!(starts_at: at(8) + (slot += 1) * 2.hours)
            SETUP_PATH.fetch(from).each { |step| appointment.transition_to!(step) }

            if ALLOWED.fetch(from, []).include?(to)
              appointment.transition_to!(to)
              expect(appointment.reload.status).to eq(to)
            else
              expect { appointment.transition_to!(to) }
                .to raise_error(Appointment::InvalidTransition, /#{from} → #{to}/)
              expect(appointment.reload.status).to eq(from)
            end
          end
        end
      end
    end

    it "cancel! frees the slot but keeps the reservation row, cancelled" do
      as_tenant(clinic_a) do
        appointment = book!(starts_at: at(10))
        reservation = appointment.reservations.sole

        appointment.cancel!

        expect(appointment.reload).to be_cancelled
        expect(reservation.reload).to be_cancelled # the row survives — history

        rebooked = book!(starts_at: at(10))
        expect(rebooked).to be_persisted
      end
    end

    it "no_show and completed keep the slot blocked — only cancelled frees" do
      as_tenant(clinic_a) do
        book!(starts_at: at(10)).transition_to!("no_show")
        expect_conflict { book!(starts_at: at(10)) }

        book!(starts_at: at(13)).transition_to!("completed")
        expect_conflict { book!(starts_at: at(13)) }
      end
    end
  end

  # Guide 8.7: deactivation cascades to the resource, but the model must not
  # depend on the cascade — plant the half-state directly (deactivated user,
  # still-active resource) and book! must refuse at its own entrance.
  describe "deactivated practitioner half-state (guide 8.7)" do
    it "refuses to book a deactivated user even when their resource is still active" do
      as_tenant(clinic_a) do
        practitioner.update!(deactivated_at: Time.current)
        expect(resource.reload.deactivated_at).to be_nil, "the half-state must be planted, not cascaded"

        expect { book!(starts_at: at(10)) }.to raise_error(ActiveRecord::RecordNotFound)
      end
    end
  end

  # Guide 8.6: two racing inserts can deadlock inside the exclusion-constraint
  # check instead of raising ExclusionViolation — the loser is by definition
  # conflicting, so it must surface as Conflict, never a 500. The interleaving
  # can't be forced deterministically from spec code (recorded TDD note), so
  # the rescue mapping is asserted directly.
  describe "deadlock loser maps to Conflict (guide 8.6)" do
    before do
      allow(Reservation).to receive(:derive)
        .and_raise(ActiveRecord::Deadlocked, "PG::TRDeadlockDetected: deadlock detected")
    end

    it "book! raises Conflict when the reservation insert loses a deadlock" do
      as_tenant(clinic_a) do
        expect_conflict { book!(starts_at: at(10)) }
      end
    end

    it "reschedule! raises Conflict when the reservation shift loses a deadlock" do
      appointment = nil
      allow(Reservation).to receive(:derive).and_call_original
      as_tenant(clinic_a) { appointment = book!(starts_at: at(10)) }
      allow(Reservation).to receive(:derive)
        .and_raise(ActiveRecord::Deadlocked, "PG::TRDeadlockDetected: deadlock detected")

      as_tenant(clinic_a) do
        expect_conflict { appointment.reschedule!(at(13)) }
        expect(appointment.reload.starts_at).to eq(at(10)),
          "the losing reschedule must roll back cleanly"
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
