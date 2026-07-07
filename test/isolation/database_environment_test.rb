require "test_helper"

# Meta-tests: if any of these fail, the rest of the isolation suite proves
# nothing — it would be exercising the wrong role or unprotected tables.
class DatabaseEnvironmentTest < ActiveSupport::TestCase
  test "suite connects as the runtime role, not the owner" do
    assert_equal "openvisit_runtime",
      ActiveRecord::Base.connection.select_value("SELECT current_user"),
      "Tests must run as the runtime role — as the owner/superuser, RLS is " \
      "silently not exercised and this suite proves nothing"
  end

  test "runtime role cannot bypass RLS" do
    assert_equal false, ActiveRecord::Base.connection.select_value(
      "SELECT rolbypassrls FROM pg_roles WHERE rolname = current_user"
    )
  end

  test "notes has row level security enabled AND forced" do
    row = ActiveRecord::Base.connection.select_one(<<~SQL)
      SELECT relrowsecurity, relforcerowsecurity
      FROM pg_class WHERE oid = 'public.notes'::regclass
    SQL
    assert_equal true, row["relrowsecurity"], "RLS not ENABLED on notes"
    assert_equal true, row["relforcerowsecurity"],
      "RLS not FORCED on notes — the table owner would bypass the policy"
  end

  test "tenant_isolation policy guards both reads and writes" do
    row = ActiveRecord::Base.connection.select_one(<<~SQL)
      SELECT qual, with_check FROM pg_policies
      WHERE schemaname = 'public' AND tablename = 'notes'
        AND policyname = 'tenant_isolation'
    SQL
    assert_not_nil row, "tenant_isolation policy is missing from notes"
    assert_includes row["qual"], "app.current_tenant",
      "policy USING clause does not read app.current_tenant"
    assert_includes row["with_check"], "app.current_tenant",
      "policy has no WITH CHECK — writes with a foreign tenant_id would pass"
  end
end
