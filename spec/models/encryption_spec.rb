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
end
