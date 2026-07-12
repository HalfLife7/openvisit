require "rails_helper"

# Checklist item 8 — full-request level: a page served for one tenant must
# never contain another tenant's data, through the entire stack (host
# resolution → both isolation layers → render). The tenant-data surface is
# the staff patients roster (Phase 1 Step 2) — the public pages render no
# tenant-owned data since the Note scratch model retired.
RSpec.describe "Request-level isolation", type: :request do
  # NOTE: use `get "/"`, not `get root_url` — url helpers memoize the host,
  # so a second `host!` within one example would be ignored.

  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before do
    create_patient!(clinic_a, first_name: "Alpha", last_name: "Reqsecret")
    create_patient!(clinic_b, first_name: "Bravo", last_name: "Reqsecret")
  end

  it "shows A's patients and never B's on clinic A's staff roster" do
    host! "app.openvisit.ca"
    sign_in_as "reception", tenant: clinic_a

    get "/patients"
    expect(response).to have_http_status(:ok)
    expect(roster_names).to eq([ "Alpha Reqsecret" ])
    expect(response.body).not_to include("Bravo Reqsecret")
  end

  it "shows B's patients and never A's on clinic B's staff roster" do
    host! "app.openvisit.ca"
    sign_in_as "reception", tenant: clinic_b

    get "/patients"
    expect(response).to have_http_status(:ok)
    expect(roster_names).to eq([ "Bravo Reqsecret" ])
    expect(response.body).not_to include("Alpha Reqsecret")
  end

  it "renders no patient data on the public clinic pages" do
    host! "clinic-a.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(clinic_a.name)
    expect(response.body).not_to include("Reqsecret")
    expect(response.body).not_to include(clinic_b.name)
  end

  it "returns 404 with no tenant data for an unknown subdomain" do
    host! "no-such-clinic.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include("Reqsecret")
  end

  it "leaks no tenant data on the apex" do
    host! "openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Reqsecret")
  end

  it "redirects the unauthenticated staff surface to sign-in with no tenant data (Step 7)" do
    host! "app.openvisit.ca"
    get "/patients"
    expect(response).to have_http_status(:redirect)
    expect(response.headers["Location"]).to end_with("/session/new")
    follow_redirect!
    expect(response.body).not_to include("Reqsecret")
  end

  def roster_names
    Nokogiri::HTML(response.body).css("#patients li").map { |li| li.text.strip }
  end
end
