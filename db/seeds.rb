# Two tenants are a permanent fixture of dev life: a single-tenant environment
# cannot surface cross-tenant leaks. Idempotent — safe to run repeatedly.
Tenant.find_or_create_by!(subdomain: "clinic-a") { |t| t.name = "Clinic A (Dev)" }
Tenant.find_or_create_by!(subdomain: "clinic-b") { |t| t.name = "Clinic B (Dev)" }

# One dev staff admin per tenant (Step 7). Seeded UNenrolled on purpose:
# TOTP enrollment is interactive (scan the QR on first sign-in — the app
# corrals you there). Dev-only password, never used outside development.
if Rails.env.development?
  Tenant.find_each do |tenant|
    ActsAsTenant.with_tenant(tenant) do
      User.find_or_create_by!(email_address: "admin@#{tenant.subdomain}.test") do |user|
        user.password = "password-for-dev"
        user.role = "admin"
      end
      # A second bookable persona per tenant (Phase 1 Step 4). Created
      # directly — the invite flow can't run in seeds, and enrollment state
      # doesn't matter here.
      User.find_or_create_by!(email_address: "practitioner@#{tenant.subdomain}.test") do |user|
        user.password = "password-for-dev"
        user.role = "practitioner"
      end
    end
  end
end

# One location per tenant (Phase 1 Step 1). Deliberately different zones so
# timezone bugs have a chance to show in dev. locations is RLS'd with FORCE —
# even the owner needs app.current_tenant set — so this seed sets BOTH tenant
# layers, the same shape as ApplicationController#with_tenant.
LOCATION_ZONES = { "clinic-a" => "America/Toronto", "clinic-b" => "America/Vancouver" }.freeze
Tenant.find_each do |tenant|
  ActiveRecord::Base.transaction do
    ActiveRecord::Base.connection.exec_query(
      "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
    )
    ActsAsTenant.with_tenant(tenant) do
      Location.find_or_create_by!(name: "Main Clinic") do |location|
        location.time_zone = LOCATION_ZONES.fetch(tenant.subdomain, "America/Toronto")
      end
    end
  end
end

# Bookability (Phase 1 Step 4): the dev admin and practitioner each carry an
# active practitioner resource, so the calendar/booking steps have someone to
# book. resources is RLS'd with FORCE — both tenant layers, same as locations.
if Rails.env.development?
  Tenant.find_each do |tenant|
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant) do
        %w[admin practitioner].each do |role|
          user = User.find_by!(email_address: "#{role}@#{tenant.subdomain}.test")
          Resource.find_or_create_by!(user:) { |resource| resource.kind = "practitioner" }
        end
      end
    end
  end
end

# Two weeks of appointments around today (Phase 1 Step 6), so the calendar
# renders a realistic clinic day out of the box. Everything goes through
# Appointment.book! — the seed path and the production path are the same.
# Idempotency contract: check for an existing appointment (patient + start)
# BEFORE booking; book! raises Conflict on drift and is never rescued here.
def seed_appointment!(patient:, practitioner:, service:, location:, starts_at:, status: "booked")
  appointment = Appointment.find_by(patient:, starts_at:)
  appointment ||= Appointment.book!(patient:, practitioner:, service:, location:, starts_at:)
  if appointment.status != status && Appointment::TRANSITIONS.fetch(appointment.status, []).include?(status)
    appointment.transition_to!(status)
  end
  appointment
end

if Rails.env.development?
  Tenant.find_each do |tenant|
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant) do
        location = Location.first!
        zone     = location.tz
        admin        = User.find_by!(email_address: "admin@#{tenant.subdomain}.test")
        practitioner = User.find_by!(email_address: "practitioner@#{tenant.subdomain}.test")

        # Three services: one with a buffer, one carrying a practitioner
        # override (guide 6.4). Attributes apply on create only — edits made
        # in the running app survive a re-seed.
        consult = Service.find_or_create_by!(name: "Initial Consultation") do |s|
          s.duration_minutes = 60
          s.buffer_minutes   = 15
          s.price_cents      = 12_000
        end
        follow_up = Service.find_or_create_by!(name: "Follow-up Visit") do |s|
          s.duration_minutes = 30
          s.buffer_minutes   = 0
          s.price_cents      = 7_500
        end
        extended = Service.find_or_create_by!(name: "Extended Treatment") do |s|
          s.duration_minutes = 90
          s.buffer_minutes   = 30
          s.price_cents      = 18_000
        end
        PractitionerService.find_or_create_by!(user: practitioner, service: follow_up) do |override|
          override.duration_minutes = 45
          override.price_cents      = 9_000
        end

        patients = [
          [ "Amara", "Osei" ], [ "Bruno", "Keller" ], [ "Chloe", "Tremblay" ],
          [ "Dev", "Patel" ], [ "Elena", "Sokolova" ], [ "Farid", "Haddad" ],
          [ "Grace", "Liu" ], [ "Henrik", "Olsen" ]
        ].each_with_index.map do |(first_name, last_name), index|
          email = "seed-#{index + 1}@patients.test" # the deterministic lookup key
          Patient.find_by(email:) || Patient.create!(
            first_name:, last_name:, email:,
            date_of_birth: format("19%02d-%02d-15", 60 + index * 4, index + 1),
            phone: format("555-02%02d", index)
          )
        end

        # Weekday schedule. Admin's 10:15 follow-up starts exactly at the
        # 09:00 consult's buffer edge, and the practitioner's 10:15 follow-up
        # abuts their 09:30 (45-minute override) — the back-to-back pairs.
        # Past days complete (one recurring no_show); future days stay booked
        # with a recurring cancellation, so every status is on the calendar.
        # Every varying choice (patient, no_show, cancelled) derives from the
        # DATE (day.jd), never from the day's position in the window: the
        # window moves with the run date, so a position-derived choice would
        # drift on a later re-run — a reassigned patient breaks the
        # find_by(patient:, starts_at:) idempotency key (Conflict crash), and
        # a shifted cancellation parity silently cancels different future
        # days each run. SEED_TODAY (ISO date) pins the window so the
        # two-date re-seed drill can prove this without waiting a day.
        today = ENV["SEED_TODAY"] ? Date.iso8601(ENV["SEED_TODAY"]) : Time.current.in_time_zone(zone).to_date
        weekdays = ((today - 7)..(today + 7)).reject { |d| d.saturday? || d.sunday? }
        weekdays.each do |day|
          wall = ->(hour, min = 0) { zone.local(day.year, day.month, day.day, hour, min) }
          past = day < today
          base = past ? "completed" : "booked"
          slots = [
            [ admin, consult, wall.call(9), base ],
            [ admin, follow_up, wall.call(10, 15), base ],
            [ admin, extended, wall.call(11), base ],
            [ admin, follow_up, wall.call(14),
              past ? (day.jd.even? ? "no_show" : "completed") : ((day.jd % 3).zero? ? "cancelled" : "booked") ],
            [ practitioner, consult, wall.call(13), base ],
            [ practitioner, follow_up, wall.call(9, 30), base ],
            [ practitioner, follow_up, wall.call(10, 15), base ]
          ]
          slots.each_with_index do |(user, service, starts_at, status), slot_index|
            seed_appointment!(patient: patients[(day.jd + slot_index) % patients.length],
                              practitioner: user, service:, location:, starts_at:, status:)
          end
        end

        # DST transition days (2026-03-08 spring-forward, 2026-11-01
        # fall-back — Sundays, so they never collide with the weekday loop):
        # one booking either side of the 2 a.m. transition plus a daytime one,
        # for eyeballing the 23- and 25-hour days. On the ambiguous fall-back
        # 01:30, zone.local picks the first occurrence (EDT) — fine for dev.
        [ Date.new(2026, 3, 8), Date.new(2026, 11, 1) ].each do |day|
          wall = ->(hour, min = 0) { zone.local(day.year, day.month, day.day, hour, min) }
          seed_appointment!(patient: patients[0], practitioner: admin, service: consult,
                            location:, starts_at: wall.call(1, 30))
          seed_appointment!(patient: patients[1], practitioner: practitioner, service: follow_up,
                            location:, starts_at: wall.call(3))
          seed_appointment!(patient: patients[2], practitioner: admin, service: follow_up,
                            location:, starts_at: wall.call(9))
        end
      end
    end
  end
end
