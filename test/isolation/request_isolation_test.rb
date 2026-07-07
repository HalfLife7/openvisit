require "test_helper"

# Checklist item 8 — full-request level: a page served for one tenant's
# subdomain must never contain another tenant's data, through the entire
# stack (subdomain resolution → both isolation layers → render).
class RequestIsolationTest < ActionDispatch::IntegrationTest
  # NOTE: use `get "/"`, not `get root_url` — url helpers memoize the host,
  # so a second `host!` within one test would be ignored.

  setup do
    @a = tenants(:clinic_a)
    @b = tenants(:clinic_b)
    create_note!(@a, content: "alpha-request-secret")
    create_note!(@b, content: "bravo-request-secret")
  end

  test "clinic A's page shows A's data and never B's" do
    host! "clinic-a.openvisit.ca"
    get "/"
    assert_response :success
    assert_select "#notes li", text: "alpha-request-secret"
    assert_no_match "bravo-request-secret", response.body
    assert_no_match @b.name, response.body
  end

  test "clinic B's page shows B's data and never A's" do
    host! "clinic-b.openvisit.ca"
    get "/"
    assert_response :success
    assert_select "#notes li", text: "bravo-request-secret"
    assert_no_match "alpha-request-secret", response.body
    assert_no_match @a.name, response.body
  end

  test "unknown subdomain returns 404 with no tenant data" do
    host! "no-such-clinic.openvisit.ca"
    get "/"
    assert_response :not_found
    assert_no_match "alpha-request-secret", response.body
    assert_no_match "bravo-request-secret", response.body
  end

  test "surfaces without a tenant leak no tenant data" do
    [ "openvisit.ca", "app.openvisit.ca" ].each do |apex_or_staff|
      host! apex_or_staff
      get "/"
      assert_response :success
      assert_no_match "alpha-request-secret", response.body
      assert_no_match "bravo-request-secret", response.body
    end
  end
end
