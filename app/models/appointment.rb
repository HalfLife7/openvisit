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
  class InvalidTransition < StandardError; end

  # Decision record: only `cancelled` frees the reservation. Terminal states
  # have no exits; `confirmed` arrives with Phase 3 reminders.
  TRANSITIONS = {
    "booked"  => %w[arrived completed cancelled no_show],
    "arrived" => %w[completed cancelled]
  }.freeze

  def practitioner = reservations.first&.resource&.user

  # The one booking entrance. Snapshots price/duration NOW (plan §6): a later
  # price change must never retroactively alter a booked appointment.
  def self.book!(patient:, practitioner:, service:, starts_at:, location:)
    # Belt and suspenders (guide 8.7): deactivation cascades to the resource,
    # but the model entrance must refuse a deactivated user even if a cascade
    # bug ever reintroduces the half-state — never depend on the controllers'
    # User.bookable to cover for it.
    resource = Resource.active.practitioner.joins(:user).merge(User.active).find_by!(user: practitioner)
    duration = service.duration_minutes_for(practitioner)
    price    = service.price_cents_for(practitioner)
    ends_at  = starts_at + duration.minutes

    appointment = nil
    # requires_new: callers (the booking controller's around_action) may
    # already hold a transaction. A conflict must roll back only THIS
    # savepoint — a plain nested block would join and poison the outer
    # transaction, making the rescue-and-re-render below it impossible.
    transaction(requires_new: true) do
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
    raise Conflict, "time conflicts with an existing booking" if conflict?(e)
    raise
  end

  def reschedule!(new_starts_at)
    raise InvalidTransition, "cannot reschedule a #{status} appointment" unless %w[booked arrived].include?(status)
    # Everything shifts by the same delta: durations and buffers come from the
    # existing rows, never re-read from the service — snapshot semantics apply
    # to time as well as price, and each reservation keeps its own span.
    delta = new_starts_at - starts_at
    # requires_new: same reason as book! — the conflict must abort a
    # savepoint, not the caller's transaction.
    transaction(requires_new: true) do
      update!(starts_at: new_starts_at, ends_at: ends_at + delta)
      Reservation.derive do
        reservations.each { |r| r.update!(starts_at: r.starts_at + delta, ends_at: r.ends_at + delta) }
      end
    end
  rescue ActiveRecord::StatementInvalid => e
    raise Conflict, "time conflicts with an existing booking" if self.class.conflict?(e)
    raise
  end

  # Guide 8.6: two racing inserts can each find the other's uncommitted row
  # during the exclusion-constraint check and deadlock — Postgres rejects the
  # loser with TRDeadlockDetected instead of ExclusionViolation. The loser is
  # by definition conflicting, so both reject as Conflict, never a 500.
  def self.conflict?(error)
    error.is_a?(ActiveRecord::Deadlocked) || error.cause.is_a?(PG::ExclusionViolation)
  end

  def transition_to!(new_status)
    unless TRANSITIONS.fetch(status, []).include?(new_status)
      raise InvalidTransition, "#{status} → #{new_status}"
    end
    transaction do
      update!(status: new_status)
      if new_status == "cancelled"
        Reservation.derive { reservations.each { |r| r.update!(status: "cancelled") } }
      end
    end
  end
  def cancel! = transition_to!("cancelled")
end
