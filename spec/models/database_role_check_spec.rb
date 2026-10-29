require "rails_helper"

# The deploy gate behind /up (Phase 2 Step 1). The isolation meta-spec proves
# the TEST suite runs as a login RLS binds; this proves the check that keeps a
# misconfigured DEPLOY from going live agrees with it, then that each unsafe
# property is reported on its own.
RSpec.describe DatabaseRoleCheck do
  it "finds nothing wrong with the test suite's runtime login" do
    expect(described_class.problems).to eq([])
  end

  describe "each unsafe property" do
    def problems_for(**flags)
      row = { "rolsuper" => false, "rolbypassrls" => false, "owns_tables" => false, "audit_mutable" => false }
      connection = instance_double(ActiveRecord::ConnectionAdapters::PostgreSQLAdapter,
                                   select_one: row.merge(flags.transform_keys(&:to_s)))
      described_class.problems(connection)
    end

    it "reports a superuser" do
      expect(problems_for(rolsuper: true)).to eq([ "superuser" ])
    end

    it "reports a login that bypasses RLS" do
      expect(problems_for(rolbypassrls: true)).to eq([ "bypasses RLS" ])
    end

    it "reports a login that owns tables" do
      expect(problems_for(owns_tables: true)).to contain_exactly(a_string_starting_with("owns tables"))
    end

    it "reports a login that can modify audit_entries" do
      expect(problems_for(audit_mutable: true)).to eq([ "can modify audit_entries" ])
    end

    it "reports every problem at once" do
      expect(problems_for(rolsuper: true, rolbypassrls: true, owns_tables: true, audit_mutable: true).size).to eq(4)
    end
  end
end
