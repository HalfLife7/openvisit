# A held slot on a resource, guarded by the no_overlapping_reservations
# exclusion constraint — the database-level double-booking guarantee.
# Not patient data — no Audit.record here.
class Reservation < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :resource

  enum :status, %w[booked held cancelled].index_by(&:itself)
  # INVARIANT (plan §6): reservations are DERIVED from appointments, never
  # edited directly. The code-level guard lands with Appointment in Step 5;
  # until then this model has no write API beyond specs.
end
