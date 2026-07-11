# The per-table boundary checklist every new tenant-owned table runs — the
# original boundary suite (spec/isolation/tenant_boundary_spec.rb) generalized
# (Phase 1 Step 1). Usage, in a spec under spec/isolation/:
#
#   it_behaves_like "a tenant-isolated table", table: :locations, model: Location do
#     let(:create_row) { ->(tenant) { as_tenant(tenant) { create(:location, tenant:) } } }
#   end
#
# create_row must build a valid row for the given tenant THROUGH the factory
# under both tenant layers — creating the data itself exercises the layers.
RSpec.shared_examples "a tenant-isolated table" do |table:, model:|
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  # Fail closed: no tenant setting means ZERO rows, never all rows.
  it "returns zero rows from raw SQL with no tenant setting" do
    create_row.call(clinic_a)

    # Sanity: the row exists — zero-rows below must not be vacuous.
    with_rls_tenant(clinic_a) do
      expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}")).to eq(1)
    end

    # Verify no leftover setting from data setup: '' reads as NULL through
    # the policy's NULLIF — same fail-closed path as unset.
    expect([ nil, "" ]).to include(current_rls_setting),
      "leftover app.current_tenant setting — this example would not be exercising the unset path"
    expect(ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}")).to eq(0)
  end

  # Raw SQL is caught by RLS — acts_as_tenant cannot scope raw SQL.
  it "returns only the set tenant's rows from raw SQL under RLS" do
    create_row.call(clinic_a)
    create_row.call(clinic_b)

    with_rls_tenant(clinic_a) do
      tenant_ids = ActiveRecord::Base.connection.select_values("SELECT tenant_id FROM #{table}")
      expect(tenant_ids).not_to be_empty
      expect(tenant_ids.uniq).to eq([ clinic_a.id ])
    end
  end

  # Write protection: WITH CHECK rejects writes carrying a foreign tenant_id.
  it "rejects an UPDATE moving a row to a foreign tenant" do
    row = create_row.call(clinic_a)

    with_rls_tenant(clinic_a) do
      expect {
        # Savepoint so the RLS rejection doesn't poison the spec transaction.
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "UPDATE #{table} SET tenant_id = $1 WHERE id = $2", "SQL",
            [ clinic_b.id, row.id ]
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)

      # The row is untouched, still tenant A's.
      expect(
        ActiveRecord::Base.connection.select_value(
          "SELECT tenant_id FROM #{table} WHERE id = $1", "SQL", [ row.id ]
        )
      ).to eq(clinic_a.id)
    end
  end

  # App layer fail-loud: no tenant set, ORM queries raise.
  it "raises at the ORM layer with no tenant set" do
    expect(ActsAsTenant.current_tenant).to be_nil
    expect { model.all.to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    expect { model.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
