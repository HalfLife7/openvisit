# Single-use second-factor fallback codes (guide 7.3). Like totp_credentials,
# fully tenant-scoped and RLS'd — only ever touched after the tenant is
# known. Only bcrypt digests are stored; plaintext exists exactly once, in
# the response that displays a freshly generated set.
class RecoveryCode < ApplicationRecord
  CODES_PER_SET = 10
  LOW_CODES_THRESHOLD = 3

  acts_as_tenant(:tenant)
  belongs_to :user

  validates :code_digest, presence: true

  scope :unused, -> { where(used_at: nil) }

  # Fresh set for the user, invalidating any previous set. Returns the
  # plaintext codes — display them now; they cannot be recovered later.
  def self.generate_set_for(user)
    user.recovery_codes.delete_all
    Array.new(CODES_PER_SET) do
      plain = SecureRandom.alphanumeric(12)
      user.recovery_codes.create!(code_digest: BCrypt::Password.create(plain, cost: bcrypt_cost))
      display_grouped(plain)
    end
  end

  # Consumes a matching unused code. Returns the consumed record, or nil.
  def self.redeem(user, code)
    normalized = code.to_s.gsub(/[\s-]/, "")
    match = user.recovery_codes.unused.detect do |recovery_code|
      BCrypt::Password.new(recovery_code.code_digest).is_password?(normalized)
    end
    match&.update!(used_at: Time.current)
    match
  end

  # "abcd-efgh-ijkl" style, purely for readability (guide 7.3); redeem
  # strips the dashes back out.
  def self.display_grouped(plain)
    plain.scan(/.{4}/).join("-")
  end

  # Mirrors has_secure_password so the test suite gets MIN_COST.
  def self.bcrypt_cost
    ActiveModel::SecurePassword.min_cost ? BCrypt::Engine::MIN_COST : BCrypt::Engine.cost
  end
  private_class_method :bcrypt_cost
end
