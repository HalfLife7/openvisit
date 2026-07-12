# Per-practitioner override of a service's duration/price. Nullable fields
# inherit the service default; a row with both nil is legal-but-pointless.
# No "must be a practitioner" validation — bookability is Resource-based
# (Step 4) and the clinic owner is an admin (decision record).
class PractitionerService < ApplicationRecord
  include DollarField

  acts_as_tenant(:tenant)
  belongs_to :user
  belongs_to :service

  dollar_field :price_cents

  validates :user_id, uniqueness: { scope: :service_id }
  validates :duration_minutes, :price_cents,
    numericality: { allow_nil: true, greater_than: 0 }
end
