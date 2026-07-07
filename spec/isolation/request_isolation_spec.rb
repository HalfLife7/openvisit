require "rails_helper"

# Checklist item 8 — full-request level: a page served for one tenant's
# subdomain must never contain another tenant's data, through the entire
# stack (subdomain resolution → both isolation layers → render).
RSpec.describe "Request-level isolation", type: :request do
  # NOTE: use `get "/"`, not `get root_url` — url helpers memoize the host,
  # so a second `host!` within one example would be ignored.

  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before do
    create_note!(clinic_a, content: "alpha-request-secret")
    create_note!(clinic_b, content: "bravo-request-secret")
  end

  it "shows A's data and never B's on clinic A's page" do
    host! "clinic-a.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(note_contents).to eq([ "alpha-request-secret" ])
    expect(response.body).not_to include("bravo-request-secret")
    expect(response.body).not_to include(clinic_b.name)
  end

  it "shows B's data and never A's on clinic B's page" do
    host! "clinic-b.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(note_contents).to eq([ "bravo-request-secret" ])
    expect(response.body).not_to include("alpha-request-secret")
    expect(response.body).not_to include(clinic_a.name)
  end

  it "returns 404 with no tenant data for an unknown subdomain" do
    host! "no-such-clinic.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:not_found)
    expect(response.body).not_to include("alpha-request-secret")
    expect(response.body).not_to include("bravo-request-secret")
  end

  it "leaks no tenant data on the apex" do
    host! "openvisit.ca"
    get "/"
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("alpha-request-secret")
    expect(response.body).not_to include("bravo-request-secret")
  end

  it "redirects the staff surface to sign-in with no tenant data (Step 7)" do
    host! "app.openvisit.ca"
    get "/"
    expect(response).to have_http_status(:redirect)
    expect(response.headers["Location"]).to end_with("/session/new")
    follow_redirect!
    expect(response.body).not_to include("alpha-request-secret")
    expect(response.body).not_to include("bravo-request-secret")
  end

  def note_contents
    Nokogiri::HTML(response.body).css("#notes li").map(&:text)
  end
end
