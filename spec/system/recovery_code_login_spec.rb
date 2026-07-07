require "rails_helper"

# Step 7 gate, system level: a recovery code works as the second factor
# exactly once.
RSpec.describe "Recovery code login", type: :system do
  let(:clinic_a) { tenants(:clinic_a) }

  let!(:user) do
    as_tenant(clinic_a) do
      create(:user, :with_totp, email_address: "staff@clinic-a.test", password: "pw-123456789")
    end
  end
  let!(:codes) { as_tenant(clinic_a) { RecoveryCode.generate_set_for(user) } }

  def submit_password_then_code(code)
    visit staff_url
    fill_in "email_address", with: "staff@clinic-a.test"
    fill_in "password", with: "pw-123456789"
    click_button "Sign in"
    fill_in "otp_code", with: code
    click_button "Verify"
  end

  it "accepts a recovery code exactly once" do
    submit_password_then_code codes.first
    expect(page).to have_content("#{clinic_a.name} — staff")

    click_button "Sign out"
    expect(page).to have_button("Sign in")

    # The same code again: refused.
    submit_password_then_code codes.first
    expect(page).to have_content("That code didn't work")
    expect(page).not_to have_content("#{clinic_a.name} — staff")
  end
end
