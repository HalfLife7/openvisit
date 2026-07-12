# The bookable unit (Phase 1 Step 4). Practitioner-backed today; rooms and
# equipment are a later kind value, not a schema change. Bookability means
# HAVING an active practitioner resource — never the role enum (plan §6).
# Not patient data — no Audit.record here (same convention as Service).
class Resource < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :user, optional: true
  belongs_to :location, optional: true
  has_many :reservations

  enum :kind, %w[practitioner].index_by(&:itself) # rooms/equipment later
  validates :user, presence: true, if: :practitioner?
  scope :active, -> { where(deactivated_at: nil) }
end
