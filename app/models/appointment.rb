# The patient-facing booking (Phase 1 Step 5). Reservations are DERIVED from
# appointments — never edited directly (plan §6). Times are service time only;
# the buffer lives on the reservation so the exclusion constraint sees it.
class Appointment < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :patient
  belongs_to :location
  has_many :line_items, class_name: "AppointmentLineItem", dependent: :destroy
  has_many :reservations

  enum :status, %w[booked arrived completed cancelled no_show].index_by(&:itself)
  enum :source, %w[staff online].index_by(&:itself)
end
