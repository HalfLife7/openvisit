# Staff accounts (admin/practitioner/reception). Tenant-scoped at the ORM
# layer but NOT RLS'd — the one sanctioned exemption (Step 7 decision, see
# the guide): login on the flat app. surface must read this table before any
# tenant is known. Auth code paths opt out explicitly with
# ActsAsTenant.without_tenant; everything else stays scoped and fail-loud.
# Second-factor secrets live in the fully RLS'd totp_credentials and
# recovery_codes tables, never here.
class User < ApplicationRecord
  acts_as_tenant(:tenant)

  has_secure_password
  has_many :sessions, dependent: :destroy
  has_one :totp_credential, dependent: :destroy
  has_many :recovery_codes, dependent: :delete_all

  enum :role, %w[admin practitioner reception].index_by(&:itself)

  # Deactivation, not deletion — users are referenced by sessions and the
  # audit trail. Enforced at sign-in AND session resumption.
  scope :active, -> { where(deactivated_at: nil) }

  normalizes :email_address, with: ->(e) { e.strip.downcase }
  validates :email_address, presence: true
  validates_uniqueness_to_tenant :email_address

  def active? = deactivated_at.nil?
end
