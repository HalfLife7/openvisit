require "rails_helper"

# The double-booking guarantee attacked from every angle (guide 4.5). The
# no_overlapping_reservations exclusion constraint is DATABASE machinery —
# these specs prove its semantics by test, not by faith: half-open ranges,
# the cancelled-only predicate, UPDATE firing, and no self-conflict.
RSpec.describe "reservation overlap exclusion constraint", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:resource) { practitioner_resource!(clinic_a) }

  def practitioner_resource!(tenant)
    as_tenant(tenant) do
      user = create(:user, tenant:, role: "practitioner")
      create(:resource, tenant:, user:)
    end
  end

  # All times on one arbitrary UTC day — timezone rendering is Step 6's
  # problem, not this table's.
  def at(hour, min = 0) = Time.utc(2026, 8, 3, hour, min)

  # A rejected statement poisons the enclosing transaction — savepoint every
  # expected failure (Phase 0 gotcha, same mechanics as the RLS suite).
  def expect_exclusion_violation(&block)
    expect {
      ActiveRecord::Base.transaction(requires_new: true, &block)
    }.to raise_error(ActiveRecord::StatementInvalid) { |e|
      expect(e.cause).to be_a(PG::ExclusionViolation)
      expect(e.message).to include("no_overlapping_reservations")
    }
  end

  before do
    # The reservation everything below collides with: 10:00–11:00, booked.
    create_reservation!(clinic_a, resource:, starts_at: at(10), ends_at: at(11))
  end

  it "rejects an overlapping insert on the same resource" do
    expect_exclusion_violation do
      create_reservation!(clinic_a, resource:, starts_at: at(10, 30), ends_at: at(11, 30))
    end
  end

  it "rejects an identical range on the same resource" do
    expect_exclusion_violation do
      create_reservation!(clinic_a, resource:, starts_at: at(10), ends_at: at(11))
    end
  end

  it "rejects a contained range on the same resource" do
    expect_exclusion_violation do
      create_reservation!(clinic_a, resource:, starts_at: at(10, 15), ends_at: at(10, 30))
    end
  end

  it "accepts touching ranges — tstzrange is half-open, adjacent bookings must work" do
    following = create_reservation!(clinic_a, resource:, starts_at: at(11), ends_at: at(12))
    preceding = create_reservation!(clinic_a, resource:, starts_at: at(9), ends_at: at(10))
    expect(following).to be_persisted
    expect(preceding).to be_persisted
  end

  it "accepts the same range on a different resource in the same tenant" do
    other_resource = practitioner_resource!(clinic_a)
    twin = create_reservation!(clinic_a, resource: other_resource, starts_at: at(10), ends_at: at(11))
    expect(twin).to be_persisted
  end

  it "ignores cancelled rows — but flipping one back to booked while overlapped fires on UPDATE" do
    cancelled = create_reservation!(clinic_a, resource:,
      starts_at: at(10, 30), ends_at: at(11, 30), status: "cancelled")
    expect(cancelled).to be_persisted, "a cancelled row must not block the slot"

    expect_exclusion_violation do
      as_tenant(clinic_a) { Reservation.derive { cancelled.update!(status: "booked") } }
    end
  end

  it "rejects an insert overlapping a held reservation — holds block (Phase 4 waitlist depends on it)" do
    create_reservation!(clinic_a, resource:, starts_at: at(12), ends_at: at(13), status: "held")

    expect_exclusion_violation do
      create_reservation!(clinic_a, resource:, starts_at: at(12, 30), ends_at: at(13, 30))
    end
  end

  it "rejects an UPDATE moving one reservation onto another, but a row never conflicts with itself" do
    base = as_tenant(clinic_a) { Reservation.find_by!(starts_at: at(10)) }
    mover = create_reservation!(clinic_a, resource:, starts_at: at(12), ends_at: at(13))

    expect_exclusion_violation do
      as_tenant(clinic_a) { Reservation.derive { mover.update!(starts_at: at(10, 30), ends_at: at(11, 30)) } }
    end

    # Rescheduling in place: the new range overlaps the row's OWN old range.
    as_tenant(clinic_a) { Reservation.derive { base.update!(ends_at: at(11, 30)) } }
    expect(as_tenant(clinic_a) { base.reload.ends_at }).to eq(at(11, 30))
  end
end

# The spec that proves "no race condition" is literal: two committed
# transactions racing for one slot, exactly one wins.
RSpec.describe "reservation overlap under concurrency", type: :model do
  # Threads need their own DB connections; rows inside the test transaction
  # are invisible to them. So: no transactional wrapping, no fixture reuse —
  # this spec creates and deletes its own committed rows (never clinic_a).
  self.use_transactional_tests = false

  it "admits exactly one of two concurrent overlapping inserts" do
    tenant = resource = appointment = nil

    # Committed setup, as the runtime role under both tenant layers. One stub
    # appointment serves both racing inserts — the race under test is on the
    # reservations exclusion constraint, not the appointment.
    ActiveRecord::Base.transaction do
      tenant = Tenant.create!(name: "Concurrency Probe", subdomain: "concurrency-probe")
      as_tenant(tenant) do
        user = create(:user, tenant:, role: "practitioner")
        resource = create(:resource, tenant:, user:)
        patient  = create(:patient, tenant:)
        location = create(:location, tenant:)
        appointment = create(:appointment, tenant:, patient:, location:)
      end
    end

    results = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |conn|
          conn.transaction do
            conn.exec_query("SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ])
            conn.execute(<<~SQL)
              INSERT INTO reservations (tenant_id, resource_id, appointment_id, starts_at, ends_at, status, created_at, updated_at)
              VALUES (#{tenant.id}, #{resource.id}, #{appointment.id}, '2026-08-03 14:00Z', '2026-08-03 15:00Z', 'booked', now(), now())
            SQL
          end
          :ok
        rescue ActiveRecord::StatementInvalid => e
          # Guide 8.6: the loser is usually rejected with ExclusionViolation,
          # but when both inserts land inside the same few-millisecond window
          # each can find the other's uncommitted row and deadlock — the
          # invariant under test is "exactly one admitted", not which error
          # class rejected the other (observed once on CI, 2026-07-12).
          raise unless e.cause.is_a?(PG::ExclusionViolation) || e.cause.is_a?(PG::TRDeadlockDetected)
          :conflict
        end
      end
    end.map(&:value)

    # Postgres blocks the second insert until the first commits, then raises
    # — deterministic, not flaky.
    expect(results.sort).to eq(%i[conflict ok])
  ensure
    # Committed data — clean up explicitly, in FK order. Tenant-owned deletes
    # need the RLS layer set, same as the setup did; users and the tenant row
    # itself are unguarded.
    if tenant
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.exec_query(
          "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
        )
        ActiveRecord::Base.connection.execute("DELETE FROM reservations WHERE tenant_id = #{tenant.id}")
        ActiveRecord::Base.connection.execute("DELETE FROM appointments WHERE tenant_id = #{tenant.id}")
        ActiveRecord::Base.connection.execute("DELETE FROM patients WHERE tenant_id = #{tenant.id}")
        ActiveRecord::Base.connection.execute("DELETE FROM locations WHERE tenant_id = #{tenant.id}")
        ActiveRecord::Base.connection.execute("DELETE FROM resources WHERE tenant_id = #{tenant.id}")
        ActiveRecord::Base.connection.execute("DELETE FROM users WHERE tenant_id = #{tenant.id}")
      end
      tenant.delete
    end
  end
end
