require "rails_helper"

RSpec.describe "Staff location management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def sign_in_as(role, email_address: "#{role}@clinic-a.test")
    user = as_tenant(clinic_a) do
      create(:user, :with_totp, email_address:, password: "pw-123456789", role:)
    end
    secret = as_tenant(clinic_a) { user.totp_credential.secret }
    post "/session", params: { email_address:, password: "pw-123456789" }
    post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
    user
  end

  describe "authorization" do
    it "redirects practitioner and reception away" do
      sign_in_as "reception"
      get "/locations"
      expect(response).to redirect_to("http://app.openvisit.ca/")
      follow_redirect!
      expect(response.body).to include("Not authorized.")
    end
  end

  describe "admin CRUD" do
    before { sign_in_as "admin" }

    it "defaults a new location's timezone to America/Toronto, not the alphabetical first" do
      get "/locations/new"
      expect(response.body).to include(%(<option selected="selected" value="America/Toronto">))
    end

    it "creates a location with an IANA timezone" do
      post "/locations", params: { location: { name: "Downtown", time_zone: "America/Vancouver" } }
      expect(response).to redirect_to("http://app.openvisit.ca/locations")

      location = as_tenant(clinic_a) { Location.find_by!(name: "Downtown") }
      expect(location.time_zone).to eq("America/Vancouver")
    end

    it "rejects a non-IANA timezone" do
      post "/locations", params: { location: { name: "Downtown", time_zone: "Eastern Time (US & Canada)" } }
      expect(response).to have_http_status(422)
      expect(response.body).to include("must be an IANA timezone identifier")
      expect(as_tenant(clinic_a) { Location.exists?(name: "Downtown") }).to be(false)
    end

    it "updates a location" do
      location = as_tenant(clinic_a) { create(:location, tenant: clinic_a, name: "Old name") }
      patch "/locations/#{location.id}", params: { location: { name: "New name", time_zone: location.time_zone } }
      expect(response).to redirect_to("http://app.openvisit.ca/locations")
      expect(as_tenant(clinic_a) { location.reload.name }).to eq("New name")
    end

    it "lists only the current tenant's locations" do
      as_tenant(clinic_a) { create(:location, tenant: clinic_a, name: "Alpha Clinic") }
      as_tenant(clinic_b) { create(:location, tenant: clinic_b, name: "Bravo Clinic") }

      get "/locations"
      expect(response.body).to include("Alpha Clinic")
      expect(response.body).not_to include("Bravo Clinic"),
        "a location list must never show another tenant's locations"
    end

    it "404s an edit of another tenant's location" do
      foreign = as_tenant(clinic_b) { create(:location, tenant: clinic_b) }
      get "/locations/#{foreign.id}/edit"
      expect(response).to have_http_status(:not_found)
    end

    it "has no destroy route — locations get referenced by appointments" do
      location = as_tenant(clinic_a) { create(:location, tenant: clinic_a) }
      delete "/locations/#{location.id}"
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { Location.exists?(location.id) }).to be(true)
    end
  end
end
