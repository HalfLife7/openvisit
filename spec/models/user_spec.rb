require "rails_helper"

RSpec.describe User, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  # Per-clinic accounts (plan §5): email uniqueness is scoped to the tenant.
  it "rejects a duplicate email within the same tenant" do
    as_tenant(clinic_a) { create(:user, email_address: "dup@example.com") }

    as_tenant(clinic_a) do
      dup = build(:user, email_address: "dup@example.com")
      expect(dup).not_to be_valid
      expect(dup.errors[:email_address]).to be_present
    end
  end

  it "allows the same email at two different tenants" do
    as_tenant(clinic_a) { create(:user, email_address: "both@example.com") }

    as_tenant(clinic_b) do
      expect(create(:user, email_address: "both@example.com")).to be_persisted
    end
  end

  it "raises on an unscoped query — users stay fail-loud at the ORM layer" do
    expect { User.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
