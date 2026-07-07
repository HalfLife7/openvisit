require "rails_helper"

# The Step 7 design hinges on second-factor secrets living behind full
# fail-closed RLS even though the users table itself is exempt. These specs
# prove that property directly, with raw SQL that acts_as_tenant can't scope.
RSpec.describe "Second-factor secret isolation", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before do
    as_tenant(clinic_a) do
      user = create(:user, :with_totp)
      RecoveryCode.generate_set_for(user)
    end
  end

  it "returns ZERO second-factor rows when no tenant is set (fail closed)" do
    %w[totp_credentials recovery_codes].each do |table|
      count = ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}")
      expect(count).to eq(0),
        "#{table} leaked rows with no tenant setting — the fail-closed net is gone"
    end
  end

  it "hides tenant A's TOTP secret and recovery digests from tenant B's context" do
    with_rls_tenant(clinic_b) do
      expect(ActiveRecord::Base.connection.select_values("SELECT secret FROM totp_credentials")).to be_empty
      expect(ActiveRecord::Base.connection.select_values("SELECT code_digest FROM recovery_codes")).to be_empty
    end
  end

  it "rejects planting a credential under another tenant's id (WITH CHECK)" do
    user_id = as_tenant(clinic_a) { User.pick(:id) }

    with_rls_tenant(clinic_a) do
      expect {
        # requires_new INSIDE the helper: a rejected RLS statement poisons
        # the enclosing transaction, and the helper's ensure must run after
        # the savepoint rollback, not inside the aborted state.
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute(<<~SQL)
            INSERT INTO recovery_codes (tenant_id, user_id, code_digest, created_at, updated_at)
            VALUES (#{clinic_b.id}, #{user_id}, 'digest', now(), now())
          SQL
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security/)
    end
  end
end
