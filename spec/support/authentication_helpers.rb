# The one place request specs sign staff in. Three levels:
#
#   sign_in          — the password step only, for specs that exercise
#                      partial login states (wrong password, pending TOTP).
#   complete_sign_in — the full two-step flow for an existing enrolled user.
#   sign_in_as       — create an enrolled user, then the full two-step flow;
#                      the session is real, not conjured.
module AuthenticationHelpers
  PASSWORD = "pw-123456789"

  def sign_in(email_address, password)
    post "/session", params: { email_address:, password: }
  end

  def submit_totp(secret)
    post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
  end

  # The password must match the one the user was created with — the factory
  # default unless the caller overrode it.
  def complete_sign_in(user, password: "correct-horse-battery")
    secret = as_tenant(user.tenant) { user.totp_credential.secret }
    sign_in(user.email_address, password)
    submit_totp(secret)
    user
  end

  def sign_in_as(role, tenant: tenants(:clinic_a), email_address: nil)
    email_address ||= "#{role}@#{tenant.subdomain}.test"
    user = as_tenant(tenant) do
      create(:user, :with_totp, email_address:, password: PASSWORD, role:)
    end
    complete_sign_in(user, password: PASSWORD)
  end
end

RSpec.configure do |config|
  config.include AuthenticationHelpers, type: :request
end
