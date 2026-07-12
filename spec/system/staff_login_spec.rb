require "rails_helper"

# Step 7 gate, system level: password + TOTP happy path, and a wrong code
# stays out. Runs in a real browser against app.lvh.me.
RSpec.describe "Staff login", type: :system do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  let!(:user) do
    as_tenant(clinic_a) do
      create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
    end
  end
  let(:secret) { as_tenant(clinic_a) { user.totp_credential.secret } }

  before do
    create_patient!(clinic_a, first_name: "Alpha", last_name: "Syssecret")
    create_patient!(clinic_b, first_name: "Bravo", last_name: "Syssecret")
  end

  def submit_password(email_address, password)
    visit staff_url
    fill_in "email_address", with: email_address
    fill_in "password", with: password
    click_button "Sign in"
  end

  it "signs in with password + TOTP and sees only own-tenant data (happy path)" do
    submit_password "staff@clinic-a.test", "pw-123456789"

    expect(page).to have_content("Enter your authentication code")
    fill_in "otp_code", with: ROTP::TOTP.new(secret).now
    click_button "Verify"

    expect(page).to have_content("#{clinic_a.name} — staff")

    # Tenant data through a real browser: the roster shows own patients only.
    click_link "Patients"
    expect(page).to have_content("Alpha Syssecret")
    expect(page).not_to have_content("Bravo Syssecret")
  end

  it "keeps a wrong TOTP code out" do
    submit_password "staff@clinic-a.test", "pw-123456789"

    expect(page).to have_content("Enter your authentication code")
    fill_in "otp_code", with: "000000"
    click_button "Verify"

    expect(page).to have_content("That code didn't work")

    visit staff_url
    expect(page).to have_button("Sign in"),
      "a failed TOTP challenge must land back on sign-in, not the dashboard"
    expect(page).not_to have_content("Alpha Syssecret")
  end

  it "keeps a wrong password out" do
    submit_password "staff@clinic-a.test", "wrong-password"

    expect(page).to have_content("Try another email address or password")
    expect(page).not_to have_content("Enter your authentication code")
  end
end
