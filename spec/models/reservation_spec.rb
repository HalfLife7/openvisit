require "rails_helper"

# Reservation (Phase 1 Step 4): the slot-holding row the exclusion constraint
# guards. INVARIANT (plan §6): derived from appointments, never edited
# directly — the code-level guard lands with Appointment in Step 5; until
# then the only write path is spec helpers. The overlap semantics themselves
# live in spec/models/reservation_overlap_spec.rb.
RSpec.describe Reservation, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  let(:resource) do
    as_tenant(clinic_a) do
      user = create(:user, tenant: clinic_a, role: "practitioner")
      create(:resource, tenant: clinic_a, user:)
    end
  end

  it "persists a booked reservation on a resource" do
    reservation = create_reservation!(clinic_a, resource:,
      starts_at: Time.utc(2026, 8, 3, 10), ends_at: Time.utc(2026, 8, 3, 11))

    expect(reservation).to be_persisted
    expect(reservation).to be_booked
  end

  it "exposes exactly the booked | held | cancelled statuses" do
    expect(Reservation.statuses.keys).to contain_exactly("booked", "held", "cancelled")
  end

  describe "database check constraints" do
    # The model layer adds no validations for these on purpose (no write API
    # until Step 5) — the DATABASE is the guarantee, so test it raw.

    # Materialize the lazy resource OUTSIDE the expected-failure savepoints:
    # created inside one, the rollback would clear the record's in-memory id
    # and the next insert would interpolate nothing.
    before { resource }

    def raw_insert(starts_at:, ends_at:, status: "booked")
      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.connection.execute(<<~SQL)
          INSERT INTO reservations (tenant_id, resource_id, starts_at, ends_at, status, created_at, updated_at)
          VALUES (#{clinic_a.id}, #{resource.id}, '#{starts_at}', '#{ends_at}', '#{status}', now(), now())
        SQL
      end
    end

    it "rejects an empty or inverted range (reservation_range_valid)" do
      as_tenant(clinic_a) do
        expect { raw_insert(starts_at: "2026-08-03 11:00Z", ends_at: "2026-08-03 10:00Z") }
          .to raise_error(ActiveRecord::StatementInvalid) { |e|
            expect(e.cause).to be_a(PG::CheckViolation)
            expect(e.message).to include("reservation_range_valid")
          }

        expect { raw_insert(starts_at: "2026-08-03 10:00Z", ends_at: "2026-08-03 10:00Z") }
          .to raise_error(ActiveRecord::StatementInvalid) { |e|
            expect(e.cause).to be_a(PG::CheckViolation)
          }
      end
    end

    it "rejects a status outside booked | held | cancelled (reservation_status_valid)" do
      as_tenant(clinic_a) do
        expect { raw_insert(starts_at: "2026-08-03 10:00Z", ends_at: "2026-08-03 11:00Z", status: "confirmed") }
          .to raise_error(ActiveRecord::StatementInvalid) { |e|
            expect(e.cause).to be_a(PG::CheckViolation)
            expect(e.message).to include("reservation_status_valid")
          }
      end
    end
  end
end
