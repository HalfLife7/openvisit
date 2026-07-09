require "rails_helper"

# The audit log is history: INSERT and SELECT only, for everyone the app can
# ever be. The privilege meta-specs are the net that catches a future
# re-grant (bin/setup_db_roles re-applies the REVOKE after its blanket
# grant — if that line is lost, these fail).
RSpec.describe "Audit log append-only", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:user) { as_tenant(clinic_a) { create(:user) } }
  let!(:entry) { as_tenant(clinic_a) { Audit.record(actor: user, action: "spec.event") } }

  describe "database privileges of the runtime role" do
    def privilege?(kind)
      ActiveRecord::Base.connection.select_value(
        "SELECT has_table_privilege(current_user, 'audit_entries', '#{kind}')"
      )
    end

    it "keeps INSERT and SELECT (the log must be writable and readable)" do
      expect(privilege?("INSERT")).to be(true)
      expect(privilege?("SELECT")).to be(true)
    end

    it "has no UPDATE privilege" do
      expect(privilege?("UPDATE")).to be(false),
        "runtime role can UPDATE audit_entries — history is rewritable; " \
        "was the REVOKE in bin/setup_db_roles lost?"
    end

    it "has no DELETE privilege" do
      expect(privilege?("DELETE")).to be(false),
        "runtime role can DELETE from audit_entries — history is erasable; " \
        "was the REVOKE in bin/setup_db_roles lost?"
    end
  end

  it "rejects a raw SQL UPDATE (immutability is a privilege, not app code)" do
    as_tenant(clinic_a) do
      expect {
        # requires_new: the rejected statement must not poison the wrapping
        # test transaction (same pattern as the RLS expected-failure specs).
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute(
            "UPDATE audit_entries SET action = 'rewritten' WHERE id = #{entry.id}"
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /permission denied/)
    end
  end

  it "rejects a raw SQL DELETE" do
    as_tenant(clinic_a) do
      expect {
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute(
            "DELETE FROM audit_entries WHERE id = #{entry.id}"
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /permission denied/)
    end
  end

  it "blocks ORM updates and destroys (readonly after create)" do
    as_tenant(clinic_a) do
      expect { entry.update!(action: "rewritten") }
        .to raise_error(ActiveRecord::ReadOnlyRecord)
      expect { entry.destroy! }
        .to raise_error(ActiveRecord::ReadOnlyRecord)
    end
  end
end
