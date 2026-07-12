require "rails_helper"

RSpec.describe Tenant, type: :model do
  it "is valid with a name and well-formed subdomain" do
    tenant = Tenant.new(name: "Clinic C", subdomain: "clinic-c")
    expect(tenant).to be_valid
  end

  it "requires a name" do
    tenant = Tenant.new(subdomain: "clinic-c")
    expect(tenant).not_to be_valid
    expect(tenant.errors[:name]).to include("can't be blank")
  end

  it "requires a subdomain" do
    tenant = Tenant.new(name: "Clinic C")
    expect(tenant).not_to be_valid
    expect(tenant.errors[:subdomain]).to include("can't be blank")
  end

  it "rejects duplicate subdomains" do
    tenant = Tenant.new(name: "Copycat", subdomain: tenants(:clinic_a).subdomain)
    expect(tenant).not_to be_valid
    expect(tenant.errors[:subdomain]).to include("has already been taken")
  end

  it "rejects malformed subdomains" do
    %w[Clinic-C clinic_c -clinic clinic- clinic..c].each do |bad|
      tenant = Tenant.new(name: "Clinic C", subdomain: bad)
      expect(tenant).not_to be_valid, "expected #{bad.inspect} to be invalid"
      expect(tenant.errors[:subdomain]).to include("lowercase letters, numbers, hyphens")
    end
  end

  it "rejects reserved subdomains" do
    Tenant::RESERVED.each do |reserved|
      tenant = Tenant.new(name: "Squatter", subdomain: reserved)
      expect(tenant).not_to be_valid, "expected #{reserved.inspect} to be invalid"
      expect(tenant.errors[:subdomain]).to include("is reserved")
    end
  end

  # Booking-rule defaults (Phase 1 Step 3, dormant until Phase 2). Non-null
  # with clinic-sane defaults — the base layer Service#effective_* falls
  # through to, which is why none of them may ever be nil.
  it "gives new tenants non-null booking-rule defaults" do
    tenant = Tenant.new(name: "Clinic C", subdomain: "clinic-c")
    expect(tenant.min_lead_time_minutes).to eq(120)
    expect(tenant.booking_horizon_days).to eq(90)
    expect(tenant.cancellation_window_hours).to eq(24)
    expect(tenant.slot_granularity_minutes).to eq(15)
  end
end
