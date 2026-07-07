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
    end
  end
end
