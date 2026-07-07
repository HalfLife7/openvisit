require "rails_helper"

RSpec.describe "Staff authentication", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def sign_in(email_address, password)
    post "/session", params: { email_address:, password: }
  end

  describe "password sign-in" do
    before do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end

    it "signs in and sees only the own tenant's data on the dashboard" do
      create_note!(clinic_a, content: "alpha-staff-secret")
      create_note!(clinic_b, content: "bravo-staff-secret")

      sign_in "staff@clinic-a.test", "pw-123456789"
      expect(response).to redirect_to("http://app.openvisit.ca/")

      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("alpha-staff-secret")
      expect(response.body).not_to include("bravo-staff-secret")
    end

    it "rejects a wrong password and stays unauthenticated" do
      sign_in "staff@clinic-a.test", "wrong-password"
      expect(response.headers["Location"]).to end_with("/session/new")

      get "/"
      expect(response).to have_http_status(:redirect),
        "a failed sign-in must not grant access to the staff surface"
    end

    it "signs out" do
      sign_in "staff@clinic-a.test", "pw-123456789"
      delete "/session"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new")
    end
  end
end
