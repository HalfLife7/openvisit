require "test_helper"

class TenantResolutionTest < ActionDispatch::IntegrationTest
  # NOTE: use `get "/"`, not `get root_url` — url helpers memoize the host,
  # so a second `host!` within one test would be ignored.

  test "known subdomain renders its own tenant's name" do
    host! "clinic-a.openvisit.ca"
    get "/"
    assert_response :success
    assert_select "h1", tenants(:clinic_a).name

    host! "clinic-b.openvisit.ca"
    get "/"
    assert_response :success
    assert_select "h1", tenants(:clinic_b).name
  end

  test "a tenant subdomain never renders another tenant's name" do
    host! "clinic-a.openvisit.ca"
    get "/"
    assert_no_match tenants(:clinic_b).name, response.body
  end

  test "unknown subdomain returns 404" do
    host! "no-such-clinic.openvisit.ca"
    get "/"
    assert_response :not_found
  end

  test "apex domain resolves no tenant" do
    host! "openvisit.ca"
    get "/"
    assert_response :success
    assert_no_match tenants(:clinic_a).name, response.body
  end

  test "app subdomain is the staff surface, not a tenant" do
    host! "app.openvisit.ca"
    get "/"
    assert_response :success
    assert_no_match tenants(:clinic_a).name, response.body
  end
end
