require "rails_helper"

RSpec.describe PractitionerService, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def build_override(**attrs)
    as_tenant(clinic_a) do
      attrs[:user] ||= create(:user, tenant: clinic_a, role: "practitioner")
      attrs[:service] ||= create(:service, tenant: clinic_a)
      build(:practitioner_service, tenant: clinic_a, **attrs)
    end
  end

  # Validity is checked inside the tenant, as the app always does:
  # acts_as_tenant 2.0 validates the belongs_to associations against the
  # current tenant, and outside one require_tenant rightly raises.
  it "is valid with a user, a service, and no overrides — legal-but-pointless" do
    as_tenant(clinic_a) { expect(build_override).to be_valid }
  end

  # users is the single RLS exemption, so the database alone would accept a
  # clinic-a override naming a clinic-b user. acts_as_tenant 2.0 validates
  # belongs_to associations against the current tenant — pinned here so a
  # gem change or a reordered acts_as_tenant call can't silently drop it.
  it "rejects a user from another tenant" do
    clinic_b = tenants(:clinic_b)
    foreign = as_tenant(clinic_b) { create(:user, tenant: clinic_b, role: "practitioner") }

    as_tenant(clinic_a) do
      override = build_override(user: foreign)
      expect(override).not_to be_valid
      expect(override.errors[:user_id]).to include(a_string_matching("association is invalid"))
    end
  end

  it "requires a user and a service" do
    as_tenant(clinic_a) do
      user = create(:user, tenant: clinic_a, role: "practitioner")
      service = create(:service, tenant: clinic_a)
      expect(build(:practitioner_service, tenant: clinic_a, user: nil, service:)).not_to be_valid
      expect(build(:practitioner_service, tenant: clinic_a, user:, service: nil)).not_to be_valid
    end
  end

  it "rejects a second row for the same user and service" do
    as_tenant(clinic_a) do
      first = create(:practitioner_service, tenant: clinic_a,
        user: create(:user, tenant: clinic_a, role: "practitioner"),
        service: create(:service, tenant: clinic_a))

      dup = build(:practitioner_service, tenant: clinic_a,
        user: first.user, service: first.service)
      expect(dup).not_to be_valid
      expect(dup.errors[:user_id]).to include("has already been taken")
    end
  end

  it "allows the same user to override a different service" do
    as_tenant(clinic_a) do
      first = create(:practitioner_service, tenant: clinic_a,
        user: create(:user, tenant: clinic_a, role: "practitioner"),
        service: create(:service, tenant: clinic_a))

      other = build(:practitioner_service, tenant: clinic_a,
        user: first.user, service: create(:service, tenant: clinic_a))
      expect(other).to be_valid
    end
  end

  it "allows nil overrides but rejects zero or negative values" do
    as_tenant(clinic_a) do
      expect(build_override(duration_minutes: nil, price_cents: nil)).to be_valid
      expect(build_override(duration_minutes: 0)).not_to be_valid
      expect(build_override(duration_minutes: -15)).not_to be_valid
      expect(build_override(price_cents: 0)).not_to be_valid
      expect(build_override(price_cents: -100)).not_to be_valid
    end
  end

  # Dollar form boundary — blank must become nil (= inherit the service
  # default), never 0, which would mean "free" and fail validation.
  describe "#price_dollars" do
    it "converts dollar input to integer cents" do
      expect(build_override(price_dollars: "75.50").price_cents).to eq(7_550)
    end

    it "treats blank as nil — inherit the service default" do
      override = build_override(price_dollars: "")
      expect(override.price_cents).to be_nil
      as_tenant(clinic_a) { expect(override).to be_valid }
    end
  end

  it "is destroyed with its service" do
    as_tenant(clinic_a) do
      row = create(:practitioner_service, tenant: clinic_a,
        user: create(:user, tenant: clinic_a, role: "practitioner"),
        service: create(:service, tenant: clinic_a))

      expect { row.service.destroy! }.to change(PractitionerService, :count).by(-1)
    end
  end
end
