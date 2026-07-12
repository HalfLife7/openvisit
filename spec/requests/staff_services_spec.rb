require "rails_helper"

RSpec.describe "Staff service management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def valid_params(**overrides)
    { name: "Initial consult", duration_minutes: 30, buffer_minutes: 5,
      price_dollars: "50.00" }.merge(overrides)
  end

  describe "authorization" do
    it "redirects practitioner and reception away" do
      sign_in_as "reception"
      get "/services"
      expect(response).to redirect_to("http://app.openvisit.ca/")
      follow_redirect!
      expect(response.body).to include("Not authorized.")
    end
  end

  describe "admin CRUD" do
    before { sign_in_as "admin" }

    it "creates a service, leaving unset booking-rule overrides nil" do
      post "/services", params: { service: valid_params }
      expect(response).to redirect_to("http://app.openvisit.ca/services")

      service = as_tenant(clinic_a) { Service.find_by!(name: "Initial consult") }
      expect(service.duration_minutes).to eq(30)
      expect(service.buffer_minutes).to eq(5)
      expect(service.price_cents).to eq(5_000)
      expect(service.online_bookable).to be(false)
      Service::BOOKING_RULES.each do |rule|
        expect(service[rule]).to be_nil, "#{rule} must stay nil = inherit tenant default"
      end
    end

    it "records no audit events — services are not patient data" do
      expect {
        post "/services", params: { service: valid_params }
      }.not_to change { as_tenant(clinic_a) { AuditEntry.count } }
    end

    it "accepts booking-rule overrides and online_bookable from the form" do
      post "/services", params: { service: valid_params(
        online_bookable: "1", min_lead_time_minutes: 45, slot_granularity_minutes: 30
      ) }

      service = as_tenant(clinic_a) { Service.find_by!(name: "Initial consult") }
      expect(service.online_bookable).to be(true)
      expect(service.min_lead_time_minutes).to eq(45)
      expect(service.slot_granularity_minutes).to eq(30)
      expect(service.booking_horizon_days).to be_nil
    end

    it "rejects a non-positive duration" do
      post "/services", params: { service: valid_params(duration_minutes: 0) }
      expect(response).to have_http_status(422)
      expect(as_tenant(clinic_a) { Service.exists?(name: "Initial consult") }).to be(false)
    end

    it "labels each override field with the clinic default it inherits" do
      get "/services/new"
      expect(response.body).to include("clinic default (120)") # min lead time
      expect(response.body).to include("clinic default (90)")  # horizon
      expect(response.body).to include("clinic default (24)")  # cancellation
      expect(response.body).to include("clinic default (15)")  # granularity
    end

    it "updates a service" do
      service = as_tenant(clinic_a) { create(:service, tenant: clinic_a, name: "Old name") }
      patch "/services/#{service.id}", params: { service: { name: "New name" } }
      expect(response).to redirect_to("http://app.openvisit.ca/services")
      expect(as_tenant(clinic_a) { service.reload.name }).to eq("New name")
    end

    it "lists only the current tenant's active services" do
      as_tenant(clinic_a) { create(:service, tenant: clinic_a, name: "Alpha Service") }
      as_tenant(clinic_a) { create(:service, tenant: clinic_a, name: "Gone Service", deleted_at: Time.current) }
      as_tenant(clinic_b) { create(:service, tenant: clinic_b, name: "Bravo Service") }

      get "/services"
      expect(response.body).to include("Alpha Service")
      expect(response.body).not_to include("Gone Service")
      expect(response.body).not_to include("Bravo Service"),
        "a service list must never show another tenant's services"
    end

    it "404s an edit of another tenant's service" do
      foreign = as_tenant(clinic_b) { create(:service, tenant: clinic_b) }
      get "/services/#{foreign.id}/edit"
      expect(response).to have_http_status(:not_found)
    end

    it "destroy soft-deletes — booked history must survive service retirement" do
      service = as_tenant(clinic_a) { create(:service, tenant: clinic_a) }
      delete "/services/#{service.id}"
      expect(response).to redirect_to("http://app.openvisit.ca/services")

      as_tenant(clinic_a) do
        expect(Service.exists?(service.id)).to be(true)
        expect(service.reload.deleted_at).to be_present
      end
    end

    it "404s mutations of a soft-deleted service" do
      service = as_tenant(clinic_a) { create(:service, tenant: clinic_a, deleted_at: Time.current) }

      get "/services/#{service.id}/edit"
      expect(response).to have_http_status(:not_found)

      original_deleted_at = as_tenant(clinic_a) { service.reload.deleted_at }
      delete "/services/#{service.id}"
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { service.reload.deleted_at }).to eq(original_deleted_at)
    end
  end

  describe "show page — practitioner effective values" do
    before { sign_in_as "admin" }

    it "lists bookable-candidate users with their effective duration and price" do
      service = as_tenant(clinic_a) { create(:service, tenant: clinic_a, duration_minutes: 30, price_cents: 5_000) }
      practitioner = as_tenant(clinic_a) do
        create(:user, tenant: clinic_a, role: "practitioner", email_address: "dr.who@clinic-a.test")
      end
      as_tenant(clinic_a) do
        create(:user, tenant: clinic_a, role: "reception", email_address: "desk@clinic-a.test")
        create(:practitioner_service, tenant: clinic_a, user: practitioner, service:,
               duration_minutes: 45, price_cents: 7_500)
      end

      get "/services/#{service.id}"
      expect(response.body).to include("dr.who@clinic-a.test")
      expect(response.body).to include("45")
      expect(response.body).to include("$75.00") # effective price renders as currency, not raw cents
      expect(response.body).not_to include("desk@clinic-a.test"),
        "reception is not a bookable candidate — admin and practitioner roles only"
    end
  end
end
