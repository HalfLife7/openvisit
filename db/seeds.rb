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
