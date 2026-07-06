# Two tenants are a permanent fixture of dev life: a single-tenant environment
# cannot surface cross-tenant leaks. Idempotent — safe to run repeatedly.
Tenant.find_or_create_by!(subdomain: "clinic-a") { |t| t.name = "Clinic A (Dev)" }
Tenant.find_or_create_by!(subdomain: "clinic-b") { |t| t.name = "Clinic B (Dev)" }
