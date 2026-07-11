require "rails_helper"

# The boundary-crossing suite (Phase 0 Step 6, checklist items 1-6):
# proves data cannot cross tenants through the ORM, raw SQL, or writes,
# and that every layer fails CLOSED (zero rows) or LOUD (raises) — never
# open. These specs are load-bearing: never weakened, skipped, or disabled.
#
# Runs against patients (Phase 1 Step 2) — the Note scratch model these
# specs grew up on is retired. Raw-SQL assertions compare ids, not
# contents: encrypted columns hold ciphertext at the SQL layer.
RSpec.describe "Tenant boundary", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }
  let!(:patient_a) { create_patient!(clinic_a) }
  let!(:patient_b) { create_patient!(clinic_b) }

  # 1. ORM scoping: with tenant A set, Patient.all returns only A's patients.
  it "ORM: with a tenant set, Patient.all returns only that tenant's patients" do
    as_tenant(clinic_a) do
      expect(Patient.all.ids).to eq([ patient_a.id ])
    end
    as_tenant(clinic_b) do
      expect(Patient.all.ids).to eq([ patient_b.id ])
    end
  end

  # 2. Raw SQL is caught by RLS — acts_as_tenant cannot scope raw SQL.
  it "raw SQL: RLS filters SELECT to the set tenant's rows" do
    with_rls_tenant(clinic_a) do
      expect(
        ActiveRecord::Base.connection.select_values("SELECT id FROM patients")
      ).to eq([ patient_a.id ])
    end
  end

  # 3. RLS alone: app layer deliberately disabled, database still isolates.
  it "RLS alone: with acts_as_tenant disabled, raw SQL still returns only the set tenant's rows" do
    ActsAsTenant.without_tenant do
      with_rls_tenant(clinic_a) do
        expect(
          ActiveRecord::Base.connection.select_values("SELECT id FROM patients")
        ).to eq([ patient_a.id ])
      end
    end
  end

  # 4. Fail closed: no tenant setting means ZERO rows, never all rows.
  it "fails closed: raw SELECT with no tenant setting returns zero rows" do
    # Sanity: the rows exist — zero-rows below must not be vacuous.
    with_rls_tenant(clinic_a) do
      expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM patients")).to eq(1)
    end

    # Gotcha (b) from the guide: verify no leftover setting from data setup.
    # '' reads as NULL through the policy's NULLIF — same fail-closed path.
    expect([ nil, "" ]).to include(current_rls_setting),
      "leftover app.current_tenant setting — this spec would not be exercising the unset path"
    expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM patients")).to eq(0)
    expect(ActiveRecord::Base.connection.select_values("SELECT id FROM patients")).to be_empty
  end

  # 5. App layer fail-loud: no tenant set, ORM queries raise.
  it "fails loud: with no tenant set, Patient.all raises" do
    expect(ActsAsTenant.current_tenant).to be_nil
    expect { Patient.all.to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    expect { Patient.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end

  # 6. Write protection: WITH CHECK rejects writes carrying a foreign tenant_id.
  it "rejects an INSERT for tenant B while set to tenant A" do
    with_rls_tenant(clinic_a) do
      expect {
        # Savepoint so the RLS rejection doesn't poison the spec transaction.
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "INSERT INTO patients (tenant_id, first_name, last_name, created_at, updated_at) " \
            "VALUES ($1, $2, $3, now(), now())", "SQL", [ clinic_b.id, "smuggled", "record" ]
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)
    end
  end

  it "rejects an UPDATE moving a row to tenant B while set to tenant A" do
    with_rls_tenant(clinic_a) do
      expect {
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "UPDATE patients SET tenant_id = $1 WHERE id = $2", "SQL",
            [ clinic_b.id, patient_a.id ]
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)

      # The row is untouched, still tenant A's.
      expect(
        ActiveRecord::Base.connection.select_value(
          "SELECT tenant_id FROM patients WHERE id = $1", "SQL", [ patient_a.id ]
        )
      ).to eq(clinic_a.id)
    end
  end

  # Factory discipline (guide §6.0) lives with the shared checklist now —
  # see spec/isolation/patient_isolation_spec.rb.
end
