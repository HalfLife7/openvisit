require "rails_helper"

RSpec.describe User, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  # Staff emails are unique across ALL tenants (Phase 2 Step 1 review;
  # reverses Phase 0's per-tenant rule). Sign-in looks a user up by email
  # across tenants, so a second row with the same address at another clinic
  # would make that person's sign-in land on whichever row comes first.
  it "rejects a duplicate email within the same tenant" do
    as_tenant(clinic_a) { create(:user, email_address: "dup@example.com") }

    as_tenant(clinic_a) do
      dup = build(:user, email_address: "dup@example.com")
      expect(dup).not_to be_valid
      expect(dup.errors[:email_address]).to be_present
    end
  end

  it "rejects an email already used at another tenant, whatever its case" do
    as_tenant(clinic_a) { create(:user, email_address: "both@example.com") }

    as_tenant(clinic_b) do
      dup = build(:user, email_address: " Both@Example.com ")
      expect(dup).not_to be_valid
      expect(dup.errors[:email_address]).to be_present
    end
  end

  it "has the database reject a cross-tenant duplicate that skips validation" do
    as_tenant(clinic_a) { create(:user, email_address: "both@example.com") }

    as_tenant(clinic_b) do
      expect {
        # requires_new: the rejected INSERT must not poison the wrapping
        # test transaction.
        User.transaction(requires_new: true) do
          build(:user, email_address: "both@example.com").save!(validate: false)
        end
      }.to raise_error(ActiveRecord::RecordNotUnique)
    end
  end

  it "raises on an unscoped query — users stay fail-loud at the ORM layer" do
    expect { User.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
