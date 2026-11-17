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
  # resources carry a partial unique index on user_id (Step 4), so has_one
  # is honest. No dependent option: deactivation, not deletion, and the
  # open Step 4 question (deactivating a user's resource) is Step 7's.
  has_one :resource

  enum :role, %w[admin practitioner reception].index_by(&:itself), validate: true

  # One-time invitation link (Step 1 decision: no email until Phase 2 SES —
  # the admin conveys the URL). Invalidated automatically when the password
  # changes: the salt rotates when the invitee sets their password.
  generates_token_for :invitation, expires_in: 7.days do
    password_salt&.last(10)
  end

  # Deactivation, not deletion — users are referenced by sessions and the
  # audit trail. Enforced at sign-in AND session resumption.
  scope :active, -> { where(deactivated_at: nil) }

  # Who can carry a per-practitioner service override (Step 3) or be made
  # bookable (Step 4): active admin + practitioner — the clinic owner is an
  # admin (decision record), reception never books. Bookability ITSELF is
  # having an active practitioner Resource; this scope only gates who may
  # get one.
  scope :booking_candidates, -> { active.where(role: %w[admin practitioner]) }

  def booking_candidate? = active? && (admin? || practitioner?)

  # Actually bookable RIGHT NOW: an active user with an active practitioner
  # resource — the same predicate Appointment.book! enforces. The calendar
  # roster and the booking form's practitioner select both read this scope so
  # they can never drift from what book! accepts.
  scope :bookable, -> { active.joins(:resource).merge(Resource.active.practitioner) }

  # Still blocking slots: their resource holds a future non-cancelled
  # reservation. Deliberately does NOT filter on the user's or resource's
  # active flags — encumbrance is about the reservations, not employment.
  scope :encumbered, -> {
    joins(resource: :reservations)
      .where.not(reservations: { status: "cancelled" })
      .where(reservations: { ends_at: Time.current.. })
  }

  # The calendar roster (guide 8.7): bookable, OR deactivated-but-encumbered
  # — future appointments are KEPT on deactivation, so the ex-practitioner
  # must stay reachable until staff resolves each one. The booking form's
  # select stays strictly bookable.
  scope :calendar_roster, -> { where(id: bookable.select(:id)).or(where(id: encumbered.select(:id))) }

  normalizes :email_address, with: ->(e) { e.strip.downcase }
  validates :email_address, presence: true
  # Unique across ALL tenants, not per tenant (Phase 2 Step 1 review): sign-in
  # looks a user up by email across tenants. The validator queries unscoped,
  # so acts_as_tenant's default scope does not narrow it; the unique index on
  # users.email_address backs it up.
  validates :email_address, uniqueness: true

  def active? = deactivated_at.nil?

  # Gates invite regeneration: minting a fresh invitation token for a user
  # who already set their password would be a sign-in link for a live
  # account — only invited-and-never-accepted users qualify.
  def invitation_pending? = invited_at.present? && invitation_accepted_at.nil?
end
