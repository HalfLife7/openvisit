require "rails_helper"

# Meta-specs: if any of these fail, the rest of the isolation suite proves
# nothing — it would be exercising the wrong role or unprotected tables.
RSpec.describe "Database environment", type: :model do
  # The ONE sanctioned exemption (Step 7 decision, 2026-07-07 — see the
  # guide's Step 7 note): staff log in on the flat app. surface, where the
  # tenant is only known AFTER the user row is read, so a fail-closed policy
  # on users would make login impossible. users stays ORM-scoped
  # (acts_as_tenant + require_tenant); its second-factor secrets live in the
  # fully RLS'd totp_credentials and recovery_codes tables. Any OTHER table
  # added here must be a deliberate, reviewed decision — this list existing
  # is the price of the meta-spec below being universal.
  RLS_EXEMPT_TABLES = %w[users].freeze

  def tenant_owned_tables
    ActiveRecord::Base.connection.select_values(<<~SQL)
      SELECT table_name FROM information_schema.columns
      WHERE table_schema = 'public' AND column_name = 'tenant_id'
      ORDER BY table_name
    SQL
  end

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

  it "has row level security enabled AND forced on every tenant-owned table" do
    tables = tenant_owned_tables - RLS_EXEMPT_TABLES
    expect(tables).not_to be_empty

    tables.each do |table|
      row = ActiveRecord::Base.connection.select_one(<<~SQL)
        SELECT relrowsecurity, relforcerowsecurity
        FROM pg_class WHERE oid = 'public.#{table}'::regclass
      SQL
      expect(row["relrowsecurity"]).to be(true), "RLS not ENABLED on #{table}"
      expect(row["relforcerowsecurity"]).to be(true),
        "RLS not FORCED on #{table} — the table owner would bypass the policy"
    end
  end

  it "guards both reads and writes with the tenant_isolation policy on every tenant-owned table" do
    (tenant_owned_tables - RLS_EXEMPT_TABLES).each do |table|
      row = ActiveRecord::Base.connection.select_one(<<~SQL)
        SELECT qual, with_check FROM pg_policies
        WHERE schemaname = 'public' AND tablename = '#{table}'
          AND policyname = 'tenant_isolation'
      SQL
      expect(row).not_to be_nil, "tenant_isolation policy is missing from #{table}"
      expect(row["qual"]).to include("app.current_tenant"),
        "#{table} policy USING clause does not read app.current_tenant"
      expect(row["with_check"]).to include("app.current_tenant"),
        "#{table} policy has no WITH CHECK — writes with a foreign tenant_id would pass"
    end
  end

  it "keeps the exemption list honest — every exempt table really exists" do
    # A renamed/dropped table must not leave a stale exemption silently
    # widening the net.
    expect(RLS_EXEMPT_TABLES - tenant_owned_tables).to be_empty
  end
end
