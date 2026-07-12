# A held slot on a resource, guarded by the no_overlapping_reservations
# exclusion constraint — the database-level double-booking guarantee.
# Not patient data — no Audit.record here.
class Reservation < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :resource
  belongs_to :appointment

  enum :status, %w[booked held cancelled].index_by(&:itself)

  class DirectWriteForbidden < StandardError; end

  # The ONLY sanctioned write path is Appointment's derivation code. This
  # guard makes the plan-§6 invariant executable: Appointment and Reservation
  # both carry times/status by necessity; without it that duplication drifts.
  thread_mattr_accessor :derivation_in_progress
  before_save    { raise DirectWriteForbidden unless self.class.derivation_in_progress }
  before_destroy { raise DirectWriteForbidden } # reservations are cancelled, never deleted

  def self.derive
    previous = derivation_in_progress
    self.derivation_in_progress = true
    yield
  ensure
    self.derivation_in_progress = previous
  end
end
