require "rails_helper"

# Proves the KeySource seam end-to-end (guide 8.2): values are ciphertext
# at rest, models read them back transparently, and the deterministic mode
# stays queryable with where().
RSpec.describe "Encryption seam", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def raw_column_value(table, column, id)
    ActiveRecord::Base.connection.select_value(
      "SELECT #{column} FROM #{table} WHERE id = #{id.to_i}"
    )
  end

  it "stores TOTP secrets as ciphertext and reads them back transparently" do
    plaintext = ROTP::Base32.random
    credential = as_tenant(clinic_a) do
      create(:totp_credential, user: create(:user), secret: plaintext)
    end

    as_tenant(clinic_a) do
      raw = raw_column_value(:totp_credentials, :secret, credential.id)
      expect(raw).not_to include(plaintext), "secret stored in cleartext"
      expect(TotpCredential.find(credential.id).secret).to eq(plaintext)
    end
  end

  it "stores the deterministic field as ciphertext yet queryable with where()" do
    email = "someone@example.com"
    note = as_tenant(clinic_a) { create(:note, content: "scratch", lookup_email: email) }

    as_tenant(clinic_a) do
      raw = raw_column_value(:notes, :lookup_email, note.id)
      expect(raw).not_to include(email), "lookup_email stored in cleartext"
      expect(Note.where(lookup_email: email)).to contain_exactly(note)
      expect(note.reload.lookup_email).to eq(email)
    end
  end

  describe "patients — the first real PHI table (Phase 1 Step 2)" do
    let(:phi) do
      { first_name: "Firstina", last_name: "Lastova", date_of_birth: "1990-02-28",
        email: "pat.encrypted@example.com", phone: "555-0100",
        address: "1 Encrypted Way", health_card_number: "1234-567-890" }
    end

    it "stores every PHI column as ciphertext and reads them back transparently" do
      patient = as_tenant(clinic_a) { create(:patient, tenant: clinic_a, **phi) }

      as_tenant(clinic_a) do
        patient.reload
        phi.each do |column, plaintext|
          raw = raw_column_value(:patients, column, patient.id)
          expect(raw).not_to include(plaintext), "#{column} stored in cleartext"
          expect(patient.public_send(column)).to eq(plaintext)
        end
      end
    end

    it "finds a patient by email through the deterministic column" do
      patient = as_tenant(clinic_a) { create(:patient, tenant: clinic_a, email: "lookup@example.com") }

      as_tenant(clinic_a) do
        expect(Patient.where(email: "lookup@example.com")).to contain_exactly(patient)
      end
    end

    it "gives equal plaintext different ciphertexts in a non-deterministic column" do
      twin_a, twin_b = as_tenant(clinic_a) do
        [ create(:patient, tenant: clinic_a, first_name: "Same"),
          create(:patient, tenant: clinic_a, first_name: "Same") ]
      end

      as_tenant(clinic_a) do
        raw_a = raw_column_value(:patients, :first_name, twin_a.id)
        raw_b = raw_column_value(:patients, :first_name, twin_b.id)
        expect(raw_a).not_to eq(raw_b), "non-deterministic encryption must not repeat ciphertext"
      end
    end
  end
end
