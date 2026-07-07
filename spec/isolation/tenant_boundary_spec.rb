require "rails_helper"

# The boundary-crossing suite (Phase 0 Step 6, checklist items 1-6):
# proves data cannot cross tenants through the ORM, raw SQL, or writes,
# and that every layer fails CLOSED (zero rows) or LOUD (raises) — never
# open. These specs are load-bearing: never weakened, skipped, or disabled.
RSpec.describe "Tenant boundary", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }
  let!(:note_a) { create_note!(clinic_a, content: "alpha-secret") }
  let!(:note_b) { create_note!(clinic_b, content: "bravo-secret") }

  # 1. ORM scoping: with tenant A set, Note.all returns only A's notes.
  it "ORM: with a tenant set, Note.all returns only that tenant's notes" do
    as_tenant(clinic_a) do
      expect(Note.all.ids).to eq([ note_a.id ])
    end
    as_tenant(clinic_b) do
      expect(Note.all.ids).to eq([ note_b.id ])
    end
  end

  # 2. Raw SQL is caught by RLS — acts_as_tenant cannot scope raw SQL.
  it "raw SQL: RLS filters SELECT to the set tenant's rows" do
    with_rls_tenant(clinic_a) do
      expect(
        ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
      ).to eq([ "alpha-secret" ])
    end
  end

  # 3. RLS alone: app layer deliberately disabled, database still isolates.
  it "RLS alone: with acts_as_tenant disabled, raw SQL still returns only the set tenant's rows" do
    ActsAsTenant.without_tenant do
      with_rls_tenant(clinic_a) do
        expect(
          ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
        ).to eq([ "alpha-secret" ])
      end
    end
  end

  # 4. Fail closed: no tenant setting means ZERO rows, never all rows.
  it "fails closed: raw SELECT with no tenant setting returns zero rows" do
    # Sanity: the rows exist — zero-rows below must not be vacuous.
    with_rls_tenant(clinic_a) do
      expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM notes")).to eq(1)
    end

    # Gotcha (b) from the guide: verify no leftover setting from data setup.
    # '' reads as NULL through the policy's NULLIF — same fail-closed path.
    expect([ nil, "" ]).to include(current_rls_setting),
      "leftover app.current_tenant setting — this spec would not be exercising the unset path"
    expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM notes")).to eq(0)
    expect(ActiveRecord::Base.connection.select_values("SELECT content FROM notes")).to be_empty
  end

  # 5. App layer fail-loud: no tenant set, ORM queries raise.
  it "fails loud: with no tenant set, Note.all raises" do
    expect(ActsAsTenant.current_tenant).to be_nil
    expect { Note.all.to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    expect { Note.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end

  # 6. Write protection: WITH CHECK rejects writes carrying a foreign tenant_id.
  it "rejects an INSERT for tenant B while set to tenant A" do
    with_rls_tenant(clinic_a) do
      expect {
        # Savepoint so the RLS rejection doesn't poison the spec transaction.
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "INSERT INTO notes (tenant_id, content, created_at, updated_at) " \
            "VALUES ($1, $2, now(), now())", "SQL", [ clinic_b.id, "smuggled" ]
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
            "UPDATE notes SET tenant_id = $1 WHERE id = $2", "SQL",
            [ clinic_b.id, note_a.id ]
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)

      # The row is untouched, still tenant A's.
      expect(
        ActiveRecord::Base.connection.select_value(
          "SELECT tenant_id FROM notes WHERE id = $1", "SQL", [ note_a.id ]
        )
      ).to eq(clinic_a.id)
    end
  end

  # Factory discipline (guide §6.0): a tenant-owned factory must never
  # invent a tenant silently — no tenant anywhere means RAISE, not conjure.
  it "factory discipline: create(:note) with no tenant anywhere raises and creates no tenant" do
    expect {
      expect { create(:note) }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    }.not_to change(Tenant, :count)
  end
end
