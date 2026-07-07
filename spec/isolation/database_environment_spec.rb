require "rails_helper"

# Meta-specs: if any of these fail, the rest of the isolation suite proves
# nothing — it would be exercising the wrong role or unprotected tables.
RSpec.describe "Database environment", type: :model do
  it "connects as the runtime role, not the owner" do
    expect(ActiveRecord::Base.connection.select_value("SELECT current_user"))
      .to eq("openvisit_runtime"),
      "Tests must run as the runtime role — as the owner/superuser, RLS is " \
      "silently not exercised and this suite proves nothing"
  end

  it "cannot bypass RLS" do
    expect(
      ActiveRecord::Base.connection.select_value(
        "SELECT rolbypassrls FROM pg_roles WHERE rolname = current_user"
      )
    ).to be(false)
  end

  it "has row level security enabled AND forced on notes" do
    row = ActiveRecord::Base.connection.select_one(<<~SQL)
      SELECT relrowsecurity, relforcerowsecurity
      FROM pg_class WHERE oid = 'public.notes'::regclass
    SQL
    expect(row["relrowsecurity"]).to be(true), "RLS not ENABLED on notes"
    expect(row["relforcerowsecurity"]).to be(true),
      "RLS not FORCED on notes — the table owner would bypass the policy"
  end

  it "guards both reads and writes with the tenant_isolation policy" do
    row = ActiveRecord::Base.connection.select_one(<<~SQL)
      SELECT qual, with_check FROM pg_policies
      WHERE schemaname = 'public' AND tablename = 'notes'
        AND policyname = 'tenant_isolation'
    SQL
    expect(row).not_to be_nil, "tenant_isolation policy is missing from notes"
    expect(row["qual"]).to include("app.current_tenant"),
      "policy USING clause does not read app.current_tenant"
    expect(row["with_check"]).to include("app.current_tenant"),
      "policy has no WITH CHECK — writes with a foreign tenant_id would pass"
  end
end
