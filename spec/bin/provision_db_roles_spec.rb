require "rails_helper"
require "open3"

# bin/provision_db_roles only PRINTS SQL (the developer pipes it into psql on
# the droplet), so the spec checks the text. The provisioning drill in the
# Phase 2 guide (Step 1 "Done when") proves the SQL against a real server.
RSpec.describe "bin/provision_db_roles" do
  def provision(*args)
    Open3.capture3("bin/provision_db_roles", *args, chdir: Rails.root.to_s)
  end

  {
    "production" => { prefix: "openvisit_production", owner: "openvisit_owner", runtime: "openvisit_runtime" },
    "staging" => { prefix: "openvisit_staging", owner: "openvisit_staging_owner", runtime: "openvisit_staging_runtime" }
  }.each do |env, names|
    context env do
      let(:sql) do
        out, err, status = provision(env)
        expect(status).to be_success, err
        out
      end
      let(:databases) { [ names[:prefix], *%w[cache queue cable].map { |suffix| "#{names[:prefix]}_#{suffix}" } ] }

      it "gives the owner BYPASSRLS without superuser rights" do
        owner_line = sql.lines.find { |line| line.start_with?("ALTER ROLE #{names[:owner]} ") }
        expect(owner_line).to include("NOSUPERUSER", "BYPASSRLS")
        expect(owner_line).not_to include("NOBYPASSRLS")
      end

      it "binds the runtime login with NOBYPASSRLS" do
        runtime_line = sql.lines.find { |line| line.start_with?("ALTER ROLE #{names[:runtime]} ") }
        expect(runtime_line).to include("NOSUPERUSER", "NOBYPASSRLS")
      end

      it "revokes CONNECT from PUBLIC on all four databases" do
        databases.each do |db|
          expect(sql).to include("REVOKE ALL ON DATABASE #{db} FROM PUBLIC;")
          expect(sql).to include("GRANT CONNECT ON DATABASE #{db} TO #{names[:runtime]};")
        end
      end

      it "sets default privileges FOR ROLE the owner, so migration-created tables reach the runtime login" do
        expect(sql).to include("ALTER DEFAULT PRIVILEGES FOR ROLE #{names[:owner]} IN SCHEMA public")
      end

      it "keeps audit_entries append-only for the runtime login" do
        expect(sql).to include("REVOKE UPDATE, DELETE, TRUNCATE ON public.audit_entries FROM #{names[:runtime]}")
      end

      it "reads passwords through psql variables, never literal text" do
        expect(sql).to include("PASSWORD :'owner_pw'", "PASSWORD :'runtime_pw'")
        expect(sql).to include("\\getenv owner_pw OWNER_PW", "\\getenv runtime_pw RUNTIME_PW")
        expect(sql).not_to match(/PASSWORD '[^']/)
      end
    end
  end

  it "refuses an unknown environment" do
    _out, err, status = provision("development")
    expect(status).not_to be_success
    expect(err).to include("Usage")
  end

  it "refuses to run without an environment" do
    _out, _err, status = provision
    expect(status).not_to be_success
  end
end
