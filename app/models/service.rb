# A bookable service with clinic-wide defaults. Not patient data — services
# carry no PHI and record no audit events (the Audit.record convention covers
# patient data only).
class Service < ApplicationRecord
  include DollarField

  acts_as_tenant(:tenant)
  has_many :practitioner_services, dependent: :destroy

  dollar_field :price_cents

  validates :name, presence: true
  validates :duration_minutes, :price_cents, numericality: { greater_than: 0 }
  validates :buffer_minutes, numericality: { greater_than_or_equal_to: 0 }

  scope :active, -> { where(deleted_at: nil) }

  # Most-specific-wins (plan §6): service override, else tenant default.
  # Never returns nil — tenant columns are non-null. Dormant until Phase 2.
  BOOKING_RULES = %i[min_lead_time_minutes booking_horizon_days
                     cancellation_window_hours slot_granularity_minutes].freeze
  BOOKING_RULES.each do |rule|
    define_method(:"effective_#{rule}") { self[rule] || tenant[rule] }
  end

  # Per-practitioner resolution — the ONE lookup Step 5 snapshots from.
  def duration_minutes_for(user)  = override_for(user)&.duration_minutes || duration_minutes
  def price_cents_for(user)       = override_for(user)&.price_cents      || price_cents

  private

  def override_for(user) = practitioner_services.find_by(user:)
end
