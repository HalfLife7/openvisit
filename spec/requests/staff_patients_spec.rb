require "rails_helper"

# Staff patient roster (Phase 1 Step 2): the first controller that reads and
# writes real PHI. All staff roles manage the roster (reception included);
# only restore is admin-gated. Every action leaves an audit trace, and
# metadata never carries PHI — field names and counts only.
RSpec.describe "Staff patient management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def audit_entries(action)
    as_tenant(clinic_a) { AuditEntry.where(action:).order(:id).to_a }
  end

  def create_patient_in(tenant, **attrs)
    as_tenant(tenant) { create(:patient, tenant:, **attrs) }
  end

  describe "authorization" do
    it "redirects unauthenticated access to sign-in" do
      get "/patients"
      expect(response.headers["Location"]).to end_with("/session/new")
    end

    it "lets reception manage the roster but reserves restore for admins" do
      patient = create_patient_in(clinic_a)
      as_tenant(clinic_a) { patient.soft_delete! }

      sign_in_as "reception"
      get "/patients"
      expect(response).to have_http_status(:ok)

      post "/patients/#{patient.id}/restore"
      expect(response).to redirect_to("http://app.openvisit.ca/")
      follow_redirect!
      expect(response.body).to include("Not authorized.")
      expect(as_tenant(clinic_a) { patient.reload.deleted_at }).to be_present,
        "a refused restore must not restore"
    end
  end

  describe "the roster" do
    before { sign_in_as "reception" }

    it "lists only the current tenant's active patients, audited as a search" do
      shown  = create_patient_in(clinic_a, first_name: "Alpha", last_name: "Shown")
      hidden = create_patient_in(clinic_a, first_name: "Alpha", last_name: "Hidden")
      as_tenant(clinic_a) { hidden.soft_delete! }
      create_patient_in(clinic_b, first_name: "Bravo", last_name: "Foreign")

      get "/patients"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Alpha Shown")
      expect(response.body).not_to include("Alpha Hidden"),
        "the roster must not list soft-deleted patients"
      expect(response.body).not_to include("Bravo Foreign"),
        "a roster must never show another tenant's patients"

      entry = audit_entries("patient.searched").sole
      expect(entry.metadata).to eq("result_count" => 1),
        "a plain roster browse is a listing of patient names — it leaves the same trace"
    end

    it "searches by exact email and by name substring, audited without the query" do
      create_patient_in(clinic_a, first_name: "Alice", last_name: "Aardvark", email: "alice@example.com")
      create_patient_in(clinic_a, first_name: "Bob", last_name: "Babbage", email: "bob@example.com")

      get "/patients", params: { q: "alice@example.com" }
      expect(response.body).to include("Alice Aardvark")
      expect(response.body).not_to include("Bob Babbage")

      get "/patients", params: { q: "babb" }
      expect(response.body).to include("Bob Babbage")
      expect(response.body).not_to include("Alice Aardvark")

      searches = audit_entries("patient.searched")
      expect(searches.length).to eq(2)
      searches.each do |entry|
        expect(entry.metadata).to eq("result_count" => 1)
        expect(entry.metadata.to_s.downcase).not_to include("alice"),
          "the query string is PHI (a name) and must never be audited"
        expect(entry.metadata.to_s.downcase).not_to include("babb")
      end
    end

    it "caps results at 50" do
      51.times { |i| create_patient_in(clinic_a, first_name: "Cap", last_name: format("Fill%02d", i)) }

      get "/patients", params: { q: "cap" }
      expect(Nokogiri::HTML(response.body).css("#patients li").length).to eq(50)
      expect(audit_entries("patient.searched").sole.metadata).to eq("result_count" => 50)
    end
  end

  describe "viewing a patient" do
    before { sign_in_as "reception" }

    it "shows the chart and audits patient.viewed" do
      patient = create_patient_in(clinic_a, first_name: "Vera", last_name: "Viewed")

      get "/patients/#{patient.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Vera Viewed")

      entry = audit_entries("patient.viewed").sole
      expect(entry.subject_id).to eq(patient.id)
      expect(entry.metadata).to eq({})
    end

    it "404s another tenant's patient and audits nothing" do
      foreign = create_patient_in(clinic_b)

      get "/patients/#{foreign.id}"
      expect(response).to have_http_status(:not_found)
      expect(audit_entries("patient.viewed")).to be_empty
    end
  end

  describe "creating a patient" do
    before { sign_in_as "reception" }

    it "creates from the form (DOB is a date input), normalized and audited" do
      get "/patients/new"
      expect(response.body).to include('type="date"'),
        "date_of_birth must submit ISO-8601 to match the validation"

      post "/patients", params: { patient: {
        first_name: "Nina", last_name: "New", date_of_birth: "1985-06-15",
        email: "  Nina.New@Example.COM ", phone: "555-0101",
        address: "2 Chart St", health_card_number: "9876-543-210"
      } }
      expect(response).to redirect_to("http://app.openvisit.ca/patients")

      patient = as_tenant(clinic_a) { Patient.find_by!(email: "nina.new@example.com") }
      expect(patient.date_of_birth).to eq("1985-06-15")

      entry = audit_entries("patient.created").sole
      expect(entry.subject_id).to eq(patient.id)
      expect(entry.metadata).to eq({})
    end

    it "re-renders on a validation failure without an audit event" do
      post "/patients", params: { patient: { first_name: "", last_name: "" } }
      expect(response).to have_http_status(422)
      expect(audit_entries("patient.created")).to be_empty
    end
  end

  describe "updating a patient" do
    before { sign_in_as "reception" }

    it "updates and audits the changed field NAMES, never values" do
      patient = create_patient_in(clinic_a, first_name: "Old", last_name: "Name", phone: "555-0100")

      patch "/patients/#{patient.id}", params: { patient: { first_name: "Newer", phone: "555-0199" } }
      expect(response).to redirect_to("http://app.openvisit.ca/patients")
      expect(as_tenant(clinic_a) { patient.reload.first_name }).to eq("Newer")

      entry = audit_entries("patient.updated").sole
      expect(entry.subject_id).to eq(patient.id)
      expect(entry.metadata.keys).to eq([ "changed" ])
      expect(entry.metadata["changed"]).to match_array(%w[first_name phone])
      expect(entry.metadata.to_s).not_to include("Newer"), "metadata must carry field names, never values"
      expect(entry.metadata.to_s).not_to include("555-0199")
    end

    it "re-renders on a validation failure without an audit event" do
      patient = create_patient_in(clinic_a)

      patch "/patients/#{patient.id}", params: { patient: { first_name: "" } }
      expect(response).to have_http_status(422)
      expect(audit_entries("patient.updated")).to be_empty
    end

    it "404s an edit of another tenant's patient" do
      foreign = create_patient_in(clinic_b)
      get "/patients/#{foreign.id}/edit"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "lifecycle state guards" do
    def soft_deleted_patient_in_clinic_a(**attrs)
      patient = create_patient_in(clinic_a, **attrs)
      as_tenant(clinic_a) { patient.soft_delete! }
      patient
    end

    it "still shows a soft-deleted chart (the removed banner and restore live there)" do
      patient = soft_deleted_patient_in_clinic_a(first_name: "Still", last_name: "Visible")

      sign_in_as "reception"
      get "/patients/#{patient.id}"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Still Visible")
      expect(response.body).to include("This patient was removed")
    end

    it "404s edit and update of a soft-deleted patient" do
      patient = soft_deleted_patient_in_clinic_a(first_name: "Gone", last_name: "Away")

      sign_in_as "reception"
      get "/patients/#{patient.id}/edit"
      expect(response).to have_http_status(:not_found)

      patch "/patients/#{patient.id}", params: { patient: { first_name: "Zombie" } }
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { patient.reload.first_name }).to eq("Gone"),
        "a removed chart must not be editable via direct URL"
      expect(audit_entries("patient.updated")).to be_empty
    end

    it "404s destroy of a soft-deleted patient so the original deleted_at survives" do
      patient = soft_deleted_patient_in_clinic_a
      original_deleted_at = as_tenant(clinic_a) { patient.reload.deleted_at }

      sign_in_as "reception"
      delete "/patients/#{patient.id}"
      expect(response).to have_http_status(:not_found)
      expect(as_tenant(clinic_a) { patient.reload.deleted_at }).to eq(original_deleted_at),
        "re-destroying must not rewrite the removal timestamp the audit trail anchors to"
      expect(audit_entries("patient.soft_deleted")).to be_empty
    end

    it "404s restore of a patient who was never removed" do
      patient = create_patient_in(clinic_a)

      sign_in_as "admin"
      post "/patients/#{patient.id}/restore"
      expect(response).to have_http_status(:not_found)
      expect(audit_entries("patient.restored")).to be_empty
    end
  end

  describe "soft delete and restore" do
    it "destroy soft-deletes (audited); admin restore brings it back (audited)" do
      patient = create_patient_in(clinic_a, first_name: "Del", last_name: "Eted")

      sign_in_as "reception"
      delete "/patients/#{patient.id}"
      expect(response).to redirect_to("http://app.openvisit.ca/patients")
      expect(as_tenant(clinic_a) { patient.reload.deleted_at }).to be_present
      expect(as_tenant(clinic_a) { Patient.exists?(patient.id) }).to be(true),
        "destroy must soft-delete — the row stays for restore and audits"
      expect(audit_entries("patient.soft_deleted").sole.subject_id).to eq(patient.id)

      delete "/session"
      sign_in_as "admin"
      post "/patients/#{patient.id}/restore"
      expect(response).to redirect_to("http://app.openvisit.ca/patients")
      expect(as_tenant(clinic_a) { patient.reload.deleted_at }).to be_nil
      expect(audit_entries("patient.restored").sole.subject_id).to eq(patient.id)
    end
  end
end
