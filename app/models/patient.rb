# The first real PHI model (Phase 1 Step 2). Never log or .inspect a
# Patient — exception messages and logger.debug are the leak paths
# config.filter_parameters doesn't cover.
class Patient < ApplicationRecord
  acts_as_tenant(:tenant)

  # Deterministic ONLY here — email is the lookup field (plan §5).
  encrypts :email, deterministic: true
  encrypts :first_name, :last_name, :date_of_birth, :phone, :address, :health_card_number

  normalizes :email, with: ->(e) { e.strip.downcase.presence }

  validates :first_name, :last_name, presence: true
  validates :date_of_birth, format: { with: /\A\d{4}-\d{2}-\d{2}\z/, message: "must be YYYY-MM-DD" },
                            allow_nil: true

  # No default_scope — soft-deleted rows stay reachable on purpose (restore,
  # audits); controllers use .active explicitly.
  scope :active,  -> { where(deleted_at: nil) }
  scope :deleted, -> { where.not(deleted_at: nil) }

  # Encrypted-at-rest name fields cannot be LIKE-searched — that is the point
  # of non-deterministic encryption. Strategy (guide decision, Step 2):
  #   1. If q looks like an email: exact match via the deterministic column (fast, indexed-able).
  #   2. Otherwise: decrypt-and-filter the tenant's active roster in memory.
  # Ceiling: fine for clinic-sized rosters (low thousands). If a tenant outgrows
  # it, the upgrade is a blind index (keyed HMAC of normalized name) — do NOT
  # weaken encryption to make SQL search work.
  def self.search(q)
    q = q.to_s.strip.downcase
    return none if q.blank?
    if q.match?(URI::MailTo::EMAIL_REGEXP)
      active.where(email: q)
    else
      active.select { |p| p.full_name.downcase.include?(q) }
            .sort_by { |p| [ p.last_name.downcase, p.first_name.downcase ] }
    end
  end

  def full_name = "#{first_name} #{last_name}"
  def date_of_birth_as_date = date_of_birth&.then { Date.iso8601(_1) }
  def soft_delete! = update!(deleted_at: Time.current)
  def restore!     = update!(deleted_at: nil)
end
