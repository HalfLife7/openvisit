require "rails_helper"

# Resource (Phase 1 Step 4): the bookable unit. Practitioner-backed today;
# rooms/equipment are a later kind value, not a schema change.
RSpec.describe Resource, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def create_practitioner_resource!(tenant, **attrs)
    as_tenant(tenant) do
      attrs[:user] ||= create(:user, tenant:, role: "practitioner")
      create(:resource, tenant:, **attrs)
    end
  end

  describe "validations" do
    it "accepts a practitioner resource backed by a user" do
      resource = create_practitioner_resource!(clinic_a)
      expect(resource).to be_persisted
      expect(resource).to be_practitioner
    end

    it "rejects a practitioner resource with no user" do
      as_tenant(clinic_a) do
        resource = build(:resource, tenant: clinic_a, user: nil)
        expect(resource).not_to be_valid
        expect(resource.errors[:user]).to be_present
      end
    end
  end

  describe ".active" do
    it "excludes deactivated resources" do
      active = create_practitioner_resource!(clinic_a)
      retired = create_practitioner_resource!(clinic_a, deactivated_at: Time.utc(2026, 7, 1))

      as_tenant(clinic_a) do
        expect(Resource.active).to include(active)
        expect(Resource.active).not_to include(retired)
      end
    end
  end

  describe "one resource per user (partial unique index)" do
    it "rejects a second resource for the same user at the database" do
      resource = create_practitioner_resource!(clinic_a)

      as_tenant(clinic_a) do
        expect {
          ActiveRecord::Base.transaction(requires_new: true) do
            create(:resource, tenant: clinic_a, user: resource.user)
          end
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end

    it "permits multiple userless rows — the index is partial, for later kinds" do
      # No model path builds a userless resource yet (practitioner requires
      # user), so prove the WHERE clause at the SQL layer directly.
      as_tenant(clinic_a) do
        2.times do
          ActiveRecord::Base.connection.execute(<<~SQL)
            INSERT INTO resources (tenant_id, kind, created_at, updated_at)
            VALUES (#{clinic_a.id}, 'room', now(), now())
          SQL
        end
        expect(Resource.where(user_id: nil).count).to eq(2)
      end
    end
  end
end
