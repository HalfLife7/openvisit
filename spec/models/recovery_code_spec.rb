require "rails_helper"

RSpec.describe RecoveryCode, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:user) { as_tenant(clinic_a) { create(:user) } }

  it "generates 10 grouped codes and persists only bcrypt digests" do
    codes = as_tenant(clinic_a) { described_class.generate_set_for(user) }

    expect(codes.length).to eq(10)
    expect(codes).to all(match(/\A[A-Za-z0-9]{4}-[A-Za-z0-9]{4}-[A-Za-z0-9]{4}\z/))

    as_tenant(clinic_a) do
      digests = user.recovery_codes.pluck(:code_digest)
      expect(digests).to all(start_with("$2a$"))
      codes.each { |code| expect(digests).not_to include(code.delete("-")) }
    end
  end

  it "redeems a code exactly once, dashes optional" do
    codes = as_tenant(clinic_a) { described_class.generate_set_for(user) }

    as_tenant(clinic_a) do
      expect(described_class.redeem(user, codes.first)).to be_present
      expect(described_class.redeem(user, codes.first)).to be_nil
      expect(described_class.redeem(user, codes.second.delete("-"))).to be_present
      expect(described_class.redeem(user, "not-a-code")).to be_nil
    end
  end

  it "regeneration deletes the old set" do
    old_codes = as_tenant(clinic_a) { described_class.generate_set_for(user) }
    as_tenant(clinic_a) { described_class.generate_set_for(user) }

    as_tenant(clinic_a) do
      expect(user.recovery_codes.count).to eq(10)
      expect(described_class.redeem(user, old_codes.first)).to be_nil
    end
  end
end
