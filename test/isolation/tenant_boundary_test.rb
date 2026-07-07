require "test_helper"

# The boundary-crossing suite (Phase 0 Step 6, checklist items 1-6):
# proves data cannot cross tenants through the ORM, raw SQL, or writes,
# and that every layer fails CLOSED (zero rows) or LOUD (raises) — never
# open. These tests are load-bearing: never weakened, skipped, or disabled.
class TenantBoundaryTest < ActiveSupport::TestCase
  setup do
    @a = tenants(:clinic_a)
    @b = tenants(:clinic_b)
    @note_a = create_note!(@a, content: "alpha-secret")
    @note_b = create_note!(@b, content: "bravo-secret")
  end

  # 1. ORM scoping: with tenant A set, Note.all returns only A's notes.
  test "ORM: with tenant A set, Note.all returns only A's notes" do
    as_tenant(@a) do
      assert_equal [ @note_a.id ], Note.all.ids
    end
    as_tenant(@b) do
      assert_equal [ @note_b.id ], Note.all.ids
    end
  end

  # 2. Raw SQL is caught by RLS — acts_as_tenant cannot scope raw SQL.
  test "raw SQL: RLS filters SELECT to the set tenant's rows" do
    with_rls_tenant(@a) do
      assert_equal [ "alpha-secret" ],
        ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
    end
  end

  # 3. RLS alone: app layer deliberately disabled, database still isolates.
  test "RLS alone: with acts_as_tenant disabled, raw SQL still returns only the set tenant's rows" do
    ActsAsTenant.without_tenant do
      with_rls_tenant(@a) do
        assert_equal [ "alpha-secret" ],
          ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
      end
    end
  end

  # 4. Fail closed: no tenant setting means ZERO rows, never all rows.
  test "fail closed: raw SELECT with no tenant setting returns zero rows" do
    # Sanity: the rows exist — zero-rows below must not be vacuous.
    with_rls_tenant(@a) do
      assert_equal 1, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM notes")
    end

    # Gotcha (b) from the guide: verify no leftover setting from data setup.
    # '' reads as NULL through the policy's NULLIF — same fail-closed path.
    assert_includes [ nil, "" ], current_rls_setting,
      "leftover app.current_tenant setting — this test would not be exercising the unset path"
    assert_equal 0, ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM notes")
    assert_empty ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
  end

  # 5. App layer fail-loud: no tenant set, ORM queries raise.
  test "fail loud: with no tenant set, Note.all raises" do
    assert_nil ActsAsTenant.current_tenant
    assert_raises(ActsAsTenant::Errors::NoTenantSet) { Note.all.to_a }
    assert_raises(ActsAsTenant::Errors::NoTenantSet) { Note.count }
  end

  # 6. Write protection: WITH CHECK rejects writes carrying a foreign tenant_id.
  test "write protection: INSERT for tenant B while set to tenant A is rejected" do
    with_rls_tenant(@a) do
      error = assert_raises(ActiveRecord::StatementInvalid) do
        # Savepoint so the RLS rejection doesn't poison the test transaction.
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "INSERT INTO notes (tenant_id, content, created_at, updated_at) " \
            "VALUES ($1, $2, now(), now())", "SQL", [ @b.id, "smuggled" ]
          )
        end
      end
      assert_match(/row-level security/, error.message)
    end
  end

  test "write protection: UPDATE moving a row to tenant B while set to tenant A is rejected" do
    with_rls_tenant(@a) do
      error = assert_raises(ActiveRecord::StatementInvalid) do
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.exec_query(
            "UPDATE notes SET tenant_id = $1 WHERE id = $2", "SQL",
            [ @b.id, @note_a.id ]
          )
        end
      end
      assert_match(/row-level security/, error.message)

      # The row is untouched, still tenant A's.
      assert_equal @a.id, ActiveRecord::Base.connection.select_value(
        "SELECT tenant_id FROM notes WHERE id = $1", "SQL", [ @note_a.id ]
      )
    end
  end

  # Factory discipline (guide §6.0): a tenant-owned factory must never
  # invent a tenant silently — no tenant anywhere means RAISE, not conjure.
  test "factory discipline: create(:note) with no tenant anywhere raises and creates no tenant" do
    assert_no_difference -> { Tenant.count } do
      assert_raises(ActsAsTenant::Errors::NoTenantSet) { create(:note) }
    end
  end
end
