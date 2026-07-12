require "rails_helper"

# Patient (Phase 1 Step 2): the first real PHI model. Everything here runs
# under tenant context — patients is an RLS'd table like any other. The
# encryption proofs live in spec/models/encryption_spec.rb; the boundary
# checklist in spec/isolation/patient_isolation_spec.rb.
RSpec.describe Patient, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def build_patient(**attrs)
    build(:patient, tenant: clinic_a, **attrs)
  end

  describe "validations" do
    it "requires first and last name" do
      as_tenant(clinic_a) do
        patient = build_patient(first_name: nil, last_name: nil)
        expect(patient).not_to be_valid
        expect(patient.errors[:first_name]).to include("can't be blank")
        expect(patient.errors[:last_name]).to include("can't be blank")
      end
    end

    it "accepts a YYYY-MM-DD date of birth, or none at all" do
      as_tenant(clinic_a) do
        expect(build_patient(date_of_birth: "1990-02-28")).to be_valid
        expect(build_patient(date_of_birth: nil)).to be_valid
      end
    end

    it "rejects every other date shape" do
      as_tenant(clinic_a) do
        [ "1990-2-8", "19900228", "Feb 28 1990", "1990/02/28", "someday" ].each do |bad|
          expect(build_patient(date_of_birth: bad)).not_to be_valid,
            "#{bad.inspect} must not pass the ISO-8601 format validation"
        end
      end
    end
  end

  describe "email normalization" do
    it "strips, downcases, and turns blank into nil" do
      as_tenant(clinic_a) do
        expect(build_patient(email: "  Pat.Doe@Example.COM ").email).to eq("pat.doe@example.com")
        expect(build_patient(email: "   ").email).to be_nil
      end
    end
  end

  describe "conveniences" do
    it "joins full_name and parses date_of_birth_as_date" do
      as_tenant(clinic_a) do
        patient = build_patient(first_name: "Pat", last_name: "Doe", date_of_birth: "1990-02-28")
        expect(patient.full_name).to eq("Pat Doe")
        expect(patient.date_of_birth_as_date).to eq(Date.new(1990, 2, 28))
        expect(build_patient(date_of_birth: nil).date_of_birth_as_date).to be_nil
      end
    end
  end

  describe "soft delete" do
    it "hides from .active but stays reachable, and restore! brings it back" do
      as_tenant(clinic_a) do
        patient = create(:patient, tenant: clinic_a)
        expect(Patient.active).to contain_exactly(patient)

        patient.soft_delete!
        expect(Patient.active).to be_empty
        expect(Patient.deleted).to contain_exactly(patient)
        # No default_scope on purpose: restore and audits need the row.
        expect(Patient.find(patient.id)).to eq(patient)

        patient.restore!
        expect(Patient.active).to contain_exactly(patient)
        expect(Patient.deleted).to be_empty
      end
    end
  end

  describe ".search" do
    it "returns nothing for a blank query" do
      as_tenant(clinic_a) do
        create(:patient, tenant: clinic_a)
        expect(Patient.search(nil)).to be_empty
        expect(Patient.search("   ")).to be_empty
      end
    end

    it "finds by exact email through the deterministic column, normalization applied" do
      as_tenant(clinic_a) do
        alice = create(:patient, tenant: clinic_a, email: "alice@example.com")
        create(:patient, tenant: clinic_a, email: "bob@example.com")

        expect(Patient.search("  ALICE@Example.com ")).to contain_exactly(alice)
        expect(Patient.search("nobody@example.com")).to be_empty
      end
    end

    it "matches names by case-insensitive substring, sorted by last then first name" do
      as_tenant(clinic_a) do
        carla = create(:patient, tenant: clinic_a, first_name: "Carla", last_name: "Smith")
        amy   = create(:patient, tenant: clinic_a, first_name: "Amy",   last_name: "Smith")
        oscar = create(:patient, tenant: clinic_a, first_name: "Oscar", last_name: "Smythe")
        create(:patient, tenant: clinic_a, first_name: "Zed", last_name: "Unrelated")

        expect(Patient.search("SM").to_a).to eq([ amy, carla, oscar ])
        expect(Patient.search("smi").to_a).to eq([ amy, carla ])
      end
    end

    it "excludes soft-deleted patients from both branches" do
      as_tenant(clinic_a) do
        gone = create(:patient, tenant: clinic_a, first_name: "Gone", last_name: "Person",
                                email: "gone@example.com")
        gone.soft_delete!

        expect(Patient.search("gone@example.com")).to be_empty
        expect(Patient.search("gone")).to be_empty
      end
    end
  end
end
