require "rails_helper"

RSpec.describe "Tenant resolution by subdomain", type: :request do
  # NOTE: use `get "/"`, not `get root_url` — url helpers memoize the host,
  # so a second `host!` within one example would be ignored.

  it "renders each tenant's own name on its subdomain" do
    host! "clinic-a.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(html.at_css("h1").text).to eq tenants(:clinic_a).name

    host! "clinic-b.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(html.at_css("h1").text).to eq tenants(:clinic_b).name
  end

  it "never renders another tenant's name on a tenant subdomain" do
    host! "clinic-a.openvisit.ca"
    get "/"
    expect(response.body).not_to include(tenants(:clinic_b).name)
  end

  it "returns 404 for an unknown subdomain" do
    host! "no-such-clinic.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:not_found)
  end

  it "resolves no tenant on the apex domain" do
    host! "openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(tenants(:clinic_a).name)
  end

  it "treats the app subdomain as the staff surface, not a tenant" do
    host! "app.openvisit.ca"
    get "/"
    # Not a tenant lookup (that would 404) — since Step 7 the staff surface
    # sends unauthenticated visitors to sign-in.
    expect(response).to have_http_status(:redirect)
    expect(response.headers["Location"]).to end_with("/session/new")
    follow_redirect!
    expect(response.body).not_to include(tenants(:clinic_a).name)
  end

  def html
    Nokogiri::HTML(response.body)
  end
end
