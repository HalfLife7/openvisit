# A staff user's confirmed TOTP secret. Fully tenant-scoped and RLS'd —
# readable only after the tenant is known (enrollment and the second login
# step both run with tenant context), unlike the deliberately global users
# table. Encrypted at rest via the KeySource seam (Step 8).
class TotpCredential < ApplicationRecord
  ISSUER = "openvisit".freeze

  acts_as_tenant(:tenant)
  belongs_to :user

  # Non-deterministic: never queried by value, only ever read back.
  encrypts :secret

  validates :secret, presence: true

  def totp
    ROTP::TOTP.new(secret, issuer: ISSUER)
  end

  # drift_behind: 30 tolerates one prior 30s step (guide 7.2).
  def verify(code)
    totp.verify(code.to_s.strip, drift_behind: 30)
  end
end
