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

  class Conflict < StandardError; end

  def practitioner = reservations.first&.resource&.user

  # The one booking entrance. Snapshots price/duration NOW (plan §6): a later
  # price change must never retroactively alter a booked appointment.
  def self.book!(patient:, practitioner:, service:, starts_at:, location:)
    resource = Resource.active.practitioner.find_by!(user: practitioner)
    duration = service.duration_minutes_for(practitioner)
    price    = service.price_cents_for(practitioner)
    ends_at  = starts_at + duration.minutes

    appointment = nil
    transaction do
      appointment = create!(patient:, location:, starts_at:, ends_at:)
      appointment.line_items.create!(service:, duration_minutes: duration, price_cents: price, position: 0)
      Reservation.derive do
        # Reservation spans service time + buffer — the constraint must SEE
        # buffers or manual booking can silently book inside them (plan §6).
        appointment.reservations.create!(
          resource:, starts_at:, ends_at: ends_at + service.buffer_minutes.minutes
        )
      end
    end
    appointment
  rescue ActiveRecord::StatementInvalid => e
    raise Conflict, "time conflicts with an existing booking" if e.cause.is_a?(PG::ExclusionViolation)
    raise
  end
end
