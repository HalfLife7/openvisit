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

  it "is valid with a user, a service, and no overrides — legal-but-pointless" do
    expect(build_override).to be_valid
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
    expect(build_override(duration_minutes: nil, price_cents: nil)).to be_valid
    expect(build_override(duration_minutes: 0)).not_to be_valid
    expect(build_override(duration_minutes: -15)).not_to be_valid
    expect(build_override(price_cents: 0)).not_to be_valid
    expect(build_override(price_cents: -100)).not_to be_valid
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
      expect(override).to be_valid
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
