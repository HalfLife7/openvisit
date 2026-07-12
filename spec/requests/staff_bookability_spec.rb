require "rails_helper"

# Bookability (guide 4.4): the admin-only toggle on the staff roster.
# Bookable = having an ACTIVE practitioner resource — never the role enum
# (plan §6). Eligibility = User.booking_candidates, the same scope that
# gates per-practitioner overrides; out-of-scope targets 404 like foreign
# ids (Step 3 pattern).
RSpec.describe "Staff bookability toggle", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  let!(:practitioner) do
    as_tenant(clinic_a) do
      create(:user, tenant: clinic_a, role: "practitioner",
        email_address: "practitioner@clinic-a.test")
    end
  end

  def resource_for(user)
    as_tenant(clinic_a) { Resource.find_by(user_id: user.id) }
  end

  describe "authorization" do
    it "redirects non-admin staff away" do
      sign_in_as "reception"
      post "/users/#{practitioner.id}/make_bookable"
      expect(response).to redirect_to("http://app.openvisit.ca/")
      follow_redirect!
      expect(response.body).to include("Not authorized.")
      expect(resource_for(practitioner)).to be_nil
    end
  end

  describe "as an admin" do
    let(:admin) { sign_in_as "admin" }

    before { admin }

    it "makes a practitioner bookable: an active practitioner resource appears" do
      post "/users/#{practitioner.id}/make_bookable"
      expect(response).to redirect_to("http://app.openvisit.ca/users")

      resource = resource_for(practitioner)
      expect(resource).to be_present
      expect(resource).to be_practitioner
      expect(resource.deactivated_at).to be_nil
    end

    it "removes bookability by deactivating the resource, keeping the row" do
      post "/users/#{practitioner.id}/make_bookable"
      post "/users/#{practitioner.id}/remove_bookable"
      expect(response).to redirect_to("http://app.openvisit.ca/users")

      resource = resource_for(practitioner)
      expect(resource).to be_present, "the resource row must survive — reservations will reference it"
      expect(resource.deactivated_at).to be_present
    end

    it "re-enables the SAME resource row instead of creating a second one" do
      post "/users/#{practitioner.id}/make_bookable"
      original_id = resource_for(practitioner).id

      post "/users/#{practitioner.id}/remove_bookable"
      post "/users/#{practitioner.id}/make_bookable"

      expect(as_tenant(clinic_a) { Resource.where(user_id: practitioner.id).count }).to eq(1)
      resource = resource_for(practitioner)
      expect(resource.id).to eq(original_id)
      expect(resource.deactivated_at).to be_nil
    end

    it "lets the admin make THEMSELVES bookable — the clinic owner books" do
      post "/users/#{admin.id}/make_bookable"
      expect(resource_for(admin)).to be_present
    end

    it "404s making a reception user bookable — reception never books" do
      reception = as_tenant(clinic_a) do
        create(:user, tenant: clinic_a, role: "reception", email_address: "front@clinic-a.test")
      end

      post "/users/#{reception.id}/make_bookable"
      expect(response).to have_http_status(:not_found)
      expect(resource_for(reception)).to be_nil
    end

    it "404s making a deactivated user bookable" do
      as_tenant(clinic_a) { practitioner.update!(deactivated_at: Time.current) }

      post "/users/#{practitioner.id}/make_bookable"
      expect(response).to have_http_status(:not_found)
      expect(resource_for(practitioner)).to be_nil
    end

    it "still allows REMOVING bookability from a deactivated user — cleanup stays possible" do
      post "/users/#{practitioner.id}/make_bookable"
      as_tenant(clinic_a) { practitioner.update!(deactivated_at: Time.current) }

      post "/users/#{practitioner.id}/remove_bookable"
      expect(resource_for(practitioner).deactivated_at).to be_present
    end

    it "404s a foreign tenant's user id" do
      foreign = as_tenant(clinic_b) do
        create(:user, tenant: clinic_b, role: "practitioner", email_address: "practitioner@clinic-b.test")
      end

      post "/users/#{foreign.id}/make_bookable"
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_b) { Resource.find_by(user_id: foreign.id) }).to be_nil
    end

    it "alerts on removing bookability from a user who has no resource" do
      post "/users/#{practitioner.id}/remove_bookable"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      follow_redirect!
      expect(response.body).to include("not bookable")
    end

    it "records no audit events — resources are not patient data" do
      expect {
        post "/users/#{practitioner.id}/make_bookable"
        post "/users/#{practitioner.id}/remove_bookable"
      }.not_to change { as_tenant(clinic_a) { AuditEntry.count } }
    end

    it "shows the toggle state on the roster" do
      get "/users"
      expect(response.body).to include("Make bookable")

      post "/users/#{practitioner.id}/make_bookable"
      get "/users"
      expect(response.body).to include("Remove from booking")
    end
  end
end
