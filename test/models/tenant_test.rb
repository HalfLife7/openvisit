require "test_helper"

class TenantTest < ActiveSupport::TestCase
  test "valid with a name and well-formed subdomain" do
    tenant = Tenant.new(name: "Clinic C", subdomain: "clinic-c")
    assert tenant.valid?
  end

  test "requires a name" do
    tenant = Tenant.new(subdomain: "clinic-c")
    assert_not tenant.valid?
    assert_includes tenant.errors[:name], "can't be blank"
  end

  test "requires a subdomain" do
    tenant = Tenant.new(name: "Clinic C")
    assert_not tenant.valid?
    assert_includes tenant.errors[:subdomain], "can't be blank"
  end

  test "rejects duplicate subdomains" do
    tenant = Tenant.new(name: "Copycat", subdomain: tenants(:clinic_a).subdomain)
    assert_not tenant.valid?
    assert_includes tenant.errors[:subdomain], "has already been taken"
  end

  test "rejects malformed subdomains" do
    %w[Clinic-C clinic_c -clinic clinic- clinic..c].each do |bad|
      tenant = Tenant.new(name: "Clinic C", subdomain: bad)
      assert_not tenant.valid?, "expected #{bad.inspect} to be invalid"
      assert_includes tenant.errors[:subdomain], "lowercase letters, numbers, hyphens"
    end
  end

  test "rejects reserved subdomains" do
    Tenant::RESERVED.each do |reserved|
      tenant = Tenant.new(name: "Squatter", subdomain: reserved)
      assert_not tenant.valid?, "expected #{reserved.inspect} to be invalid"
      assert_includes tenant.errors[:subdomain], "is reserved"
    end
  end
end
