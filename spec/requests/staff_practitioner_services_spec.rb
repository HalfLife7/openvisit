require "rails_helper"

RSpec.describe "Staff practitioner override management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  let(:service) { as_tenant(clinic_a) { create(:service, tenant: clinic_a, duration_minutes: 30, price_cents: 5_000) } }
  let(:practitioner) { as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "practitioner") } }

  describe "authorization" do
    it "redirects non-admins away" do
      sign_in_as "reception"
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: practitioner.id, duration_minutes: 45 } }
      expect(response).to redirect_to("http://app.openvisit.ca/")
      expect(as_tenant(clinic_a) { PractitionerService.count }).to eq(0)
    end
  end

  describe "admin round-trip" do
    before { sign_in_as "admin" }

    it "creates, updates, and destroys an override — destroy reverts to service defaults" do
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: practitioner.id, duration_minutes: 45, price_dollars: "75.00" } }
      expect(response).to redirect_to("http://app.openvisit.ca/services/#{service.id}")

      override = as_tenant(clinic_a) { PractitionerService.find_by!(user: practitioner, service:) }
      as_tenant(clinic_a) do
        expect(service.duration_minutes_for(practitioner)).to eq(45)
        expect(service.price_cents_for(practitioner)).to eq(7_500)
      end

      patch "/practitioner_services/#{override.id}",
        params: { practitioner_service: { duration_minutes: 60, price_dollars: "" } }
      expect(response).to redirect_to("http://app.openvisit.ca/services/#{service.id}")
      as_tenant(clinic_a) do
        expect(service.duration_minutes_for(practitioner)).to eq(60)
        expect(service.price_cents_for(practitioner)).to eq(5_000) # blank = revert to service default
      end

      delete "/practitioner_services/#{override.id}"
      expect(response).to redirect_to("http://app.openvisit.ca/services/#{service.id}")
      as_tenant(clinic_a) do
        expect(PractitionerService.exists?(override.id)).to be(false)
        expect(service.duration_minutes_for(practitioner)).to eq(30)
      end
    end

    it "rejects a non-positive override without creating a row" do
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: practitioner.id, duration_minutes: 0 } }
      expect(response).to have_http_status(422)
      expect(as_tenant(clinic_a) { PractitionerService.count }).to eq(0)
    end

    # Existence must not leak across the boundary: foreign rows are 404,
    # never a 422 that admits the id is real.
    it "404s an override create on another tenant's service" do
      foreign_service = as_tenant(clinic_b) { create(:service, tenant: clinic_b) }
      post "/services/#{foreign_service.id}/practitioner_services",
        params: { practitioner_service: { user_id: practitioner.id, duration_minutes: 45 } }
      expect(response).to have_http_status(:not_found)
    end

    it "404s an override create naming another tenant's user" do
      foreign_user = as_tenant(clinic_b) { create(:user, tenant: clinic_b, role: "practitioner") }
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: foreign_user.id, duration_minutes: 45 } }
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { PractitionerService.count }).to eq(0)
    end

    # The show page only offers active admin/practitioner users; a crafted
    # POST must not widen that — an out-of-scope user 404s like a foreign id.
    it "404s an override create naming a reception user" do
      reception = as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "reception") }
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: reception.id, duration_minutes: 45 } }
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { PractitionerService.count }).to eq(0)
    end

    it "404s an override create naming a deactivated user" do
      deactivated = as_tenant(clinic_a) do
        create(:user, tenant: clinic_a, role: "practitioner", deactivated_at: Time.current)
      end
      post "/services/#{service.id}/practitioner_services",
        params: { practitioner_service: { user_id: deactivated.id, duration_minutes: 45 } }
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { PractitionerService.count }).to eq(0)
    end

    it "404s update and destroy of another tenant's override" do
      foreign_override = as_tenant(clinic_b) do
        create(:practitioner_service, tenant: clinic_b,
          user: create(:user, tenant: clinic_b, role: "practitioner"),
          service: create(:service, tenant: clinic_b))
      end

      patch "/practitioner_services/#{foreign_override.id}",
        params: { practitioner_service: { duration_minutes: 60 } }
      expect(response).to have_http_status(:not_found)

      delete "/practitioner_services/#{foreign_override.id}"
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_b) { PractitionerService.exists?(foreign_override.id) }).to be(true)
    end
  end
end
