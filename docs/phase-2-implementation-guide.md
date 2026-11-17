# Phase 2 — Implementation Guide

Detailed, step-by-step instructions for executing `phase-2-build-order.md`, which carries the *why* and the ordering rationale; this document carries the *how*. The domain spec is `scheduling-saas-plan.md` (§4 booking surface and origins, §5 security and email, §6 availability and holds). Written to be used **with an AI coding assistant working in the project folder**: each step states its goal, exact actions, the specs to write, the traps, and a "Done when" gate.

Like the Phase 1 guide, this one was written in full up front (2026-10-05), before any Phase 2 step started. Expect reality to deviate in small ways. When it does, follow the repo `CLAUDE.md` rule: **stop and report the conflict, don't improvise**, and record the resolution in a "Step N decisions" subsection under that step.

**Entry gate:** the Phase 1 exit checklist is signed off (2026-10-01) and the Phase 2 build-order PR is merged (PR #44, `86469ae`). Do not start Step 1 from an unmerged docs branch.

---

## Instructions for the AI assistant (read first)

You are building **Phase 2 (online booking) of a multi-tenant healthcare scheduling SaaS** (Rails 8.1, PostgreSQL 17, Hotwire, RSpec, Kamal). Phases 0 and 1 made tenant isolation provably correct and built the scheduling core. Phase 2 opens the first anonymous write path to the public internet. Your job is to build it **on top of the existing patterns without ever stepping around them**. These rules are in addition to everything in the repo `CLAUDE.md`:

1. **One step per session, one branch + one PR per step.** Branch `step/N-short-slug` from up-to-date `main`. PR title `Phase 2 Step N — <step name>`. Open a draft PR early so CI runs. The developer merges; never commit to `main`.
2. **Every new tenant-owned table goes through `add_tenant_scoping`** (`lib/migration_helpers/tenant_scoped.rb`) and gets an isolation spec using `it_behaves_like "a tenant-isolated table"` (`spec/support/shared_examples/tenant_isolated_table.rb`). The exemption list in `spec/isolation/database_environment_spec.rb` stays exactly `%w[users]`. A table with **no** `tenant_id` (platform-level, like `tenants` and `sessions`) is allowed only where this guide says so, with a comment saying why.
3. **Every controller action that reads or writes patient data calls `Audit.record`**, now including public-surface actions. Metadata carries ids, counts, dates and status names only, **never PHI**, and never the subject's own id (it's already in `subject_id`).
4. **Every migration adding a PHI field also updates `config.filter_parameters`.** Log ids, never attributes; never `.inspect` a model with encrypted fields.
5. **Encrypted fields flow through the `KeySource` seam** (`config/initializers/encryption.rb`). Deterministic mode only for fields queried with `where`. Any new key material (this phase adds one HMAC key) is derived inside `KeySource`, never read from ENV or credentials anywhere else.
6. **Background jobs touching tenant data include `TenantScopedJob`** (first argument = `tenant_id`), and **pass ids, never records**. See the guide-level decision on job arguments below: a record argument is located *before* `around_perform` runs, with the acts_as_tenant layer switched off. From Step 6, guards in `TenantScopedJob` and `ApplicationMailer` enforce this.
7. **Every anonymous endpoint is throttled from the commit that creates it**, and never reveals whether a patient or email exists.
8. **Tenant-controlled content is untrusted on the public page.** Validate strictly (hex colours, raster images), escape always, never `html_safe`/`raw` on tenant data.
9. **Timezone discipline (unchanged):** timestamps are `timestamptz` instants; the location's IANA zone is used only at the edges. Working hours are the one new exception and are *stored* as local wall-clock minutes, because "9am every Monday" must stay 9am across DST. Never `Time.parse` server-side without a zone, and never assume a day is 24 hours.
10. **Migrations run as the owner via `bin/migrate` in dev; the app and specs connect as `openvisit_runtime`.** After anything that rebuilds the test DB, run `bin/prepare_test`. Run the suite with `bin/rspec`.
11. **Production commands are the developer's.** You prepare scripts and exact commands; the developer runs anything against the droplet (`bin/kamal …`, `ssh`, `psql` on production or staging). You may `curl` public endpoints.
12. **Exit gates verify against the deployed environment named in the gate**, not dev. This is a Phase 1 exit lesson.
13. **When uncertain about isolation, encryption, auth, audit, email deliverability, or deploys: ask the developer.** Everywhere else, prefer the most conventional Rails approach.

**Existing plumbing you must reuse, not reinvent:**

| Concern | Where it lives |
|---|---|
| Tenant scoping in migrations | `add_tenant_scoping` in `lib/migration_helpers/tenant_scoped.rb` |
| Both tenant layers in requests | `with_tenant` / `with_tenant_transaction` in `ApplicationController` |
| Staff surface (auth, tenant from user) | `Staff::BaseController` + `Authentication` concern; `require_admin` |
| Public tenant surface | `PublicController` + `TenantResolvable` (tenant from the first subdomain label) |
| Jobs | `TenantScopedJob` (`app/jobs/concerns/tenant_scoped_job.rb`; first arg = tenant_id) |
| Audit writes | `Audit.record(actor:, action:, subject:, metadata:)` in `app/models/audit.rb` |
| Encryption keys | `KeySource` — declare `encrypts` and it just works |
| The one booking entrance | `Appointment.book!` (snapshots price/duration, derives the reservation, maps conflicts to `Appointment::Conflict`, savepoint via `requires_new: true`) |
| Reservation writes | only inside `Reservation.derive { }` (`DirectWriteForbidden` otherwise) |
| Booking rules (tenant → service) | `Service#effective_min_lead_time_minutes` etc. (`Service::BOOKING_RULES`) |
| Per-practitioner duration/price | `Service#duration_minutes_for(user)` / `#price_cents_for(user)` |
| Who is bookable | `User.bookable` (active user + active practitioner resource) — the same predicate `book!` enforces |
| Location zone | `Location#tz` (an `ActiveSupport::TimeZone`); civil-day ranges built via `zone.local(...)` as in `Staff::CalendarController#day_range` |
| Test tenant plumbing | `as_tenant` / `with_rls_tenant` / `create_patient!` / `create_reservation!` in `spec/support/tenant_rls_helpers.rb` |
| Request-spec sign-in | `sign_in_as(role, tenant:)` in `spec/support/authentication_helpers.rb` |
| System specs | Playwright driver, `staff_url(path)` / `clinic_url(subdomain, path)` in `spec/support/capybara.rb` |
| Test data | FactoryBot, tenant always explicit — a factory must never invent a tenant |

---

## Decision record (settled 2026-10-05, before Step 1 — do not re-litigate)

Decisions 1–9 are the build order's pre-step round. The full wording and reasoning live in `phase-2-build-order.md`. They're summarized here so this guide stands alone. Decisions 10–12 were settled with the developer while this guide was being written, and every recommendation was accepted.

1. **Production migrations (Step 1):** migrate at container startup with separate owner credentials, unset before `exec`-ing the web server; the serving process only ever holds the runtime role. Deploys stay a single `kamal deploy`.
2. **TLS (Step 2):** per-host Let's Encrypt certificates (one `proxy.hosts` entry per served host) through the pilot. Wildcard before self-serve signup. HSTS stays host-only (no `includeSubDomains`).
3. **Working hours (Step 3):** weekly blocks per practitioner per location, several per day, effective-dated; dated exceptions add or remove whole or partial days. **No `Break` entity**: a recurring break is the gap between blocks, a one-off break is an exception.
4. **Outside working hours (Step 4):** staff may book with an explicit "book anyway?" confirmation; the public surface offers and accepts only engine-computed slots, enforced server-side.
5. **Pending until email-confirmed (Steps 7–8):** an online booking is a pending appointment whose reservation is `held` with `expires_at` = submission + 30 minutes. Confirming in time books it; otherwise the hold expires and the slot reopens. Staff see pending bookings greyed and labelled "Awaiting patient confirmation".
6. **Guest details and matching (Steps 7–8):** (a) no `Patient` row before confirmation; typed details are held separately, encrypted; (b) link to an existing chart only on an exact match of verified email + first name + last name + date of birth (case/whitespace-insensitive); anything else creates a new patient flagged for duplicate review, with a staff "this is actually patient X" merge; the guest is never told whether they matched and typed details never overwrite a chart; (c) unconfirmed details are deleted when the hold expires, leaving an ids-only audit entry.
7. **Guest form (Step 8):** first name, last name, email, phone, date of birth. Nothing else.
8. **Patient email content (Step 8):** clinic name, location address, date and time, practitioner name, confirm/cancel links. Never the service name, never anything the patient typed.
9. **Monitoring (Step 2):** Sentry (`send_default_pii` off, `before_send` scrubber proven by a spec, server-side scrubbing) plus an external uptime monitor with certificate-expiry checks, set up with staging.
10. **Who may book outside working hours (Step 4) — clarifies decision 4:** **any signed-in staff member**, after the warning. Not reception-only. The line that matters is staff versus public.
11. **Database roles for deployed environments (Steps 1–2):** each deployed environment gets **its own owner login** (not a superuser, but with `BYPASSRLS` so migrations behave exactly like dev's superuser-run migrations) **and its own runtime login** (`NOBYPASSRLS`, not the owner). Staging **shares the droplet's single Postgres server** but has its own databases and logins, and `CONNECT` on every database is revoked from `PUBLIC`, so staging's logins cannot open production's databases. The `postgres` superuser password never enters an app container.
12. **Active Storage is tenant-scoped (Step 5):** the three Active Storage tables go through `add_tenant_scoping`, the engine's generic blob routes are turned off (`config.active_storage.draw_routes = false`), and files are served only through our own tenant-aware controllers. The clinic logo is the first user; Phase 3's patient attachments inherit the same pipeline.

### Guide-level design decisions (made writing this document — flag disagreement before the affected step)

- **Job arguments are ids, never records (all steps).** Verified against the installed gems while writing this guide: ActiveJob deserializes arguments (`deserialize_arguments_if_needed`) *before* `around_perform` callbacks run, and globalid 1.4 locates records through `UnscopedLocator`, which calls `Model.unscoped`. That switches off acts_as_tenant's default scope. So a record argument is loaded with the ORM tenant layer **off** and no RLS setting. For an RLS'd table that fails closed (`RecordNotFound`); for `users`, which has no RLS, it silently succeeds. That's why today's `PasswordsMailer.reset(user).deliver_later` works at all. Rule: tenant-scoped jobs take `(tenant_id, *ids)` and load records inside `perform`. From Step 6 the rule enforces itself (§6.6): `TenantScopedJob` refuses record arguments, at enqueue and again at perform, and plain `deliver_later` raises.
- **Audit actors (settled in Step 1, not Step 7).** The build order says to settle the non-user actor shape in the first step that needs it. That turns out to be Step 1, because the tenant bootstrap task has no signed-in user. Vocabulary: `actor_type` is `"User"` (signed-in staff), `"BookingRequest"` (an anonymous guest, identified by their request, from Step 7), or `"System"` (`Audit::SYSTEM`, `actor_id` 0: operator tasks, the expiry sweeper, the email webhook).
- **`/up` verifies the database role (Step 1).** The health check that gates every Kamal deploy fails with 503 if the app is connected as a superuser, as a role with `BYPASSRLS`, as a table owner, or with UPDATE/DELETE on `audit_entries`. A misconfigured deploy then never goes live, and the old container keeps serving.
- **Staging is its own Rails environment, `RAILS_ENV=staging`, with its own credentials (Step 2).** Sharing production's `RAILS_MASTER_KEY` would mean a shared `secret_key_base`, and the staff session cookie is a signed `Session` id. A staging cookie for session 3 would then verify on production and resume production's session 3. Separate credentials also mean separate encryption keys. `config/environments/staging.rb` loads `production.rb` and overrides hostnames.
- **Hostnames come from configuration, never from the request (Steps 2, 6, 8).** Every link in an email, and every absolute URL, is built from `config.x.public_domain` through a small `Hosts` module. `request.host` is attacker-controlled input. Deployed environments also turn on `config.hosts` (Rails' Host-header allowlist).
- **Rate limiting uses rack-attack, with a host-wide baseline (Steps 5, 8).** One per-IP throttle covers **every request to a non-`app.` host**, so a new public endpoint is throttled from birth by construction. Tighter per-endpoint throttles sit on top: availability, booking submission, per email. Rack-attack rejects in middleware before the router, the session, or the tenant transaction, so a flood costs a cache increment and not a database transaction. Staff login keeps its existing Rails `rate_limit`. Email-keyed throttles use an HMAC digest of the address, never the plaintext (cache keys are stored in Solid Cache).
- **Email goes through SES over SMTP (Step 6).** No SES SDK gem; it's plain ActionMailer SMTP. The configuration set and a `tenant=<id>` message tag ride in the `X-SES-CONFIGURATION-SET` / `X-SES-MESSAGE-TAGS` headers. All mail goes through one `TenantMailDeliveryJob` (ids only), and a delivery interceptor drops mail to suppressed addresses centrally. `aws-sdk-sns` is added only to verify webhook signatures.
- **Email suppression is platform-level and keyed by digest (Step 6).** A global `email_suppressions` table (no `tenant_id`, documented as platform-level) holds an HMAC-SHA256 of the normalized address, never the address. The per-clinic part, "this patient's email bounced", lives on the clinic's own `patients` and `users` rows, found by tenant from the SES message tag.
- **Working hours hang off `resource_id`, not `user_id` (Step 3).** Rooms and equipment get availability in Phase 4 with no schema change (plan §6's resource unification). A database exclusion constraint makes overlapping blocks for one resource impossible, across locations too: nobody works two places at once.
- **Slot rules (Step 4).** The *service time* of a slot must fit inside a working window. The *buffer* may run past the end of the window (cleanup after the last client) but may never overlap another reservation; the exclusion constraint already guarantees that. Candidate starts are aligned to the slot granularity counted from each working block's start.
- **Pending and expired are appointment statuses (Step 7).** New statuses `pending` and `expired`. `appointments.patient_id` becomes nullable, but only for online appointments that are pending, expired, or cancelled (check constraint). Typed guest details live in a new `booking_requests` table. On expiry the PHI columns are nulled and the row stays as an ids-only tombstone, so an expired link says "expired, please book again" instead of "invalid link".
- **Email links never act on GET (Step 8).** Corporate mail scanners (Outlook Safe Links and similar) fetch every link in an email. Confirm and cancel links open a landing page, and the action is a POST button on that page.
- **Every patient created from an online booking is flagged for review (Steps 7–8).** This is the literal reading of decision 6b: "anything else … creates a new patient flagged for duplicate review". Staff clear each one with "Not a duplicate" or merge it. The review screen suggests candidates (same email, or same name + date of birth) computed in memory. Nothing extra is stored. *Confirmed by the developer, 2026-10-06.*
- **Public pages are JavaScript-free under a strict CSP (Step 5).** A separate `public` layout with no importmap. `default-src 'none'`, with only `img-src`, `style-src`, `font-src` and `form-action` opened to `'self'`. Brand colours are served as a tiny per-tenant stylesheet (`/brand-styles`) built from validated hex values, so no inline style is ever needed. Public views therefore contain **no `style=` attributes**.
- **Single-location UI continues (all steps).** As in Phase 1, every screen, public ones included, uses the tenant's first location (`Location.order(:id).first`). The new tables carry `location_id` so multi-location is UI work later, not a migration.
- **Practitioner names and clinic addresses (Step 5).** `users.display_name` (staff identity, not PHI) and `locations.address` arrive in Step 5. The public page and decision 8's email content need them, and today's UI only knows staff by email address.
- **Cancellation window is resolved at cancel time (Step 7)** from the service's current effective setting, not snapshotted at booking. It's a policy rule, not a price.
- **Logos have no image variants (Step 5).** PNG/JPEG/WebP only, ≤ 1 MB, the type identified from the file's bytes, and served as uploaded and sized by CSS. No `ruby-vips`, and no image processing on an anonymous request path.

---

## Step 1 — Production parity: runtime role and tenant bootstrap

**Goal:** production connects as a runtime role that row-level security binds (today it connects as the `postgres` superuser, which skips RLS entirely, `FORCE` included). Migrations run at startup as a separate owner login that is dropped before the server starts. A sanctioned tenant + first-admin bootstrap task replaces hand-typed console sessions, and a new clinic with no location is guided to create one instead of hitting a 404.

### 1.1 Branch: `step/1-production-parity`

### 1.2 Lead-time account tasks (developer, start the same day)

These take days to clear and block later steps. Start them now and record progress in the PR body:

- **AWS SES, `ca-central-1`** (Step 6): create a domain identity for `openvisit.ca` with Easy DKIM (three CNAME records), a custom MAIL FROM domain (e.g. `mail.openvisit.ca`: one MX + one SPF TXT record), and a DMARC record (`_dmarc.openvisit.ca TXT "v=DMARC1; p=none; rua=mailto:<developer address>"` to start; tighten to `quarantine` once reports look clean). Then submit the **production access request** (sandbox exit), describing transactional-only clinic email: booking confirmations and staff invitations/resets, with bounce/complaint handling via SNS. Until it's granted, SES only delivers to verified addresses.
- **DigitalOcean Spaces, TOR1** (Step 5): create two **private** buckets, `openvisit-staging` and `openvisit-production` (no CDN, file listing off), and one access key per bucket scoped to that bucket alone. Store all four values in the password manager.
- **Sentry** (Step 2): create an organization and one project (platform: Rails). Note the DSN. Under project settings → Security & Privacy, turn on the data scrubber and default scrubbers, and add these to "Additional Sensitive Fields": `name`, `birth`, `phone`, `address`, `health_card`, `email`, `token`.
- **Uptime monitor** (Step 2): any external service with HTTP keyword checks and SSL-expiry alerts (Better Stack and UptimeRobot both have free tiers that do this). Just create the account now.

### 1.3 `bin/provision_db_roles` — the deployed-environment database setup

Dev and test keep `bin/setup_db_roles` unchanged: superuser as owner, `openvisit_runtime` as runtime. Deployed environments get a new script that **prints** idempotent SQL. It touches nothing itself. The developer pipes the output into `psql` running as `postgres` inside the droplet's database container. Passwords never appear in the SQL text: psql reads them from environment variables with `\getenv` (psql 15+; the `postgres:17` image has it).

```bash
#!/usr/bin/env bash
# Prints the idempotent SQL that provisions a DEPLOYED environment's
# database logins and databases (Phase 2 Step 1, decisions 1 and 11).
# It only prints — review it, then pipe it into psql as the postgres
# superuser inside the droplet's database container:
#
#   bin/provision_db_roles production | ssh root@$OPENVISIT_PROD_HOST \
#     "docker exec -i -e OWNER_PW='$OPENVISIT_OWNER_DB_PASSWORD' \
#        -e RUNTIME_PW='$OPENVISIT_RUNTIME_DB_PASSWORD' \
#        openvisit-db psql -U postgres -v ON_ERROR_STOP=1"
#
# Passwords never appear in the SQL: psql reads OWNER_PW / RUNTIME_PW via
# \getenv. Safe to re-run at any time (it also re-applies grants).
#
# Per environment:
#   owner   — owns the databases, runs migrations at container start.
#             NOSUPERUSER, but BYPASSRLS so data migrations behave exactly
#             like dev's superuser-run migrations.
#   runtime — what the web server holds. NOBYPASSRLS, owns nothing: RLS binds it.
# CONNECT is revoked from PUBLIC on every database, so one environment's
# logins cannot open another environment's databases on the shared server.
#
# Dev and test use bin/setup_db_roles instead (superuser owner).
set -euo pipefail

case "${1:-}" in
  production) prefix=openvisit_production; owner=openvisit_owner;         runtime=openvisit_runtime ;;
  staging)    prefix=openvisit_staging;    owner=openvisit_staging_owner; runtime=openvisit_staging_runtime ;;
  *) echo "Usage: bin/provision_db_roles production|staging" >&2; exit 1 ;;
esac

cat <<SQL
\\getenv owner_pw OWNER_PW
\\getenv runtime_pw RUNTIME_PW
\\if :{?owner_pw}
\\else
DO 'BEGIN RAISE EXCEPTION ''OWNER_PW is not set''; END';
\\endif
\\if :{?runtime_pw}
\\else
DO 'BEGIN RAISE EXCEPTION ''RUNTIME_PW is not set''; END';
\\endif

SELECT 'CREATE ROLE ${owner} LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${owner}')
\\gexec
ALTER ROLE ${owner} WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE BYPASSRLS PASSWORD :'owner_pw';

SELECT 'CREATE ROLE ${runtime} LOGIN' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = '${runtime}')
\\gexec
ALTER ROLE ${runtime} WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS PASSWORD :'runtime_pw';
SQL

for db in "${prefix}" "${prefix}_cache" "${prefix}_queue" "${prefix}_cable"; do
  cat <<SQL

-- ${db}
SELECT 'CREATE DATABASE ${db} OWNER ${owner}' WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = '${db}')
\\gexec
ALTER DATABASE ${db} OWNER TO ${owner};
REVOKE ALL ON DATABASE ${db} FROM PUBLIC;
GRANT CONNECT ON DATABASE ${db} TO ${runtime};
\\connect ${db}
ALTER SCHEMA public OWNER TO ${owner};
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO ${runtime};
-- Objects created by earlier boots belong to postgres: hand them over.
-- ALTER TABLE also moves the table's indexes and owned sequences.
SELECT format('ALTER TABLE public.%I OWNER TO ${owner}', tablename)
  FROM pg_tables WHERE schemaname = 'public' AND tableowner <> '${owner}'
\\gexec
SELECT format('ALTER SEQUENCE public.%I OWNER TO ${owner}', sequencename)
  FROM pg_sequences WHERE schemaname = 'public' AND sequenceowner <> '${owner}'
\\gexec
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO ${runtime};
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO ${runtime};
-- FOR ROLE: this script runs as postgres, but future tables are created by
-- the owner's migrations. Without FOR ROLE these defaults would never apply.
ALTER DEFAULT PRIVILEGES FOR ROLE ${owner} IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO ${runtime};
ALTER DEFAULT PRIVILEGES FOR ROLE ${owner} IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO ${runtime};
-- audit_entries is append-only (Phase 0 guide 8.1). Also re-asserted at
-- every boot by db:enforce_append_only, for databases created after this ran.
SELECT 'REVOKE UPDATE, DELETE, TRUNCATE ON public.audit_entries FROM ${runtime}'
  WHERE to_regclass('public.audit_entries') IS NOT NULL
\\gexec
\\connect postgres
SQL
done
```

`chmod +x bin/provision_db_roles`. In an unquoted heredoc, `\\` prints a single backslash. The script avoids `DO $$ … $$` blocks on purpose, because `$$` would expand to the shell's PID.

### 1.4 `config/database.yml` — production selects its login by role

Replace the `production:` section's credentials. Database names stay as they are; Step 2 adds a `staging:` section.

```yaml
production:
  primary: &primary_production
    <<: *default
    database: openvisit_production
    # Which login this process holds (Phase 2 Step 1, decision 1). The web
    # server never sets OPENVISIT_DB_ROLE, so it runs as the runtime role,
    # under RLS. bin/docker-entrypoint sets it to "owner" for the migration
    # step only, then unsets the owner credentials before exec-ing the
    # server: a server started with OPENVISIT_DB_ROLE=owner finds no
    # credentials and fails closed.
    <% db_role = ENV["OPENVISIT_DB_ROLE"] == "owner" ? "OWNER" : "RUNTIME" %>
    username: <%= ENV["OPENVISIT_#{db_role}_DB_USER"] %>
    password: <%= ENV["OPENVISIT_#{db_role}_DB_PASSWORD"] %>
  cache:
    <<: *primary_production
    database: openvisit_production_cache
    migrations_paths: db/cache_migrate
  queue:
    <<: *primary_production
    database: openvisit_production_queue
    migrations_paths: db/queue_migrate
  cable:
    <<: *primary_production
    database: openvisit_production_cable
    migrations_paths: db/cable_migrate
```

Use `ENV[...]`, never `ENV.fetch`: `database.yml` is also evaluated by the keyless `SECRET_KEY_BASE_DUMMY=1 assets:precompile` Docker build stage, which has no database environment at all.

### 1.5 `bin/docker-entrypoint`

```bash
#!/bin/bash -e

# Running the server: create/migrate the databases first — as the OWNER
# login (Phase 2 Step 1, decision 1). DDL needs it; the web server must
# never hold it. db:enforce_append_only re-asserts the audit_entries REVOKE
# for databases whose tables were created after provisioning.
if [ "${@: -2:1}" == "./bin/rails" ] && [ "${@: -1:1}" == "server" ]; then
  OPENVISIT_DB_ROLE=owner ./bin/rails db:prepare db:enforce_append_only
fi

# Drop the owner credentials before anything else runs: Puma (with Solid
# Queue inside it) and every `kamal app exec` run without --reuse hold only
# the runtime login. `docker exec` sessions (the --reuse aliases: console,
# shell, dbc) skip this script and can read them; accepted (Step 1 gotchas).
unset OPENVISIT_OWNER_DB_USER OPENVISIT_OWNER_DB_PASSWORD

exec "${@}"
```

`lib/tasks/db_privileges.rake`:

```ruby
namespace :db do
  # Run by bin/docker-entrypoint as the owner, after db:prepare. Idempotent.
  # bin/provision_db_roles revokes these too, but only for tables that existed
  # when it ran; a fresh environment's audit_entries is created afterwards by
  # db:prepare, and the owner's default privileges would grant UPDATE/DELETE.
  desc "Re-assert audit_entries is append-only for the runtime login"
  task enforce_append_only: :environment do
    runtime = ENV.fetch("OPENVISIT_RUNTIME_DB_USER")
    connection = ActiveRecord::Base.connection
    connection.execute(
      "REVOKE UPDATE, DELETE, TRUNCATE ON public.audit_entries FROM #{connection.quote_table_name(runtime)}"
    )
  end
end
```

### 1.6 `config/deploy.yml` and `.kamal/secrets`

In `deploy.yml`, the app no longer receives `POSTGRES_PASSWORD`. That secret stays only on the `db` accessory.

```yaml
env:
  secret:
    - RAILS_MASTER_KEY
    - OPENVISIT_RUNTIME_DB_PASSWORD
    - OPENVISIT_OWNER_DB_PASSWORD
  clear:
    SOLID_QUEUE_IN_PUMA: true
    DB_HOST: openvisit-db
    OPENVISIT_RUNTIME_DB_USER: openvisit_runtime
    OPENVISIT_OWNER_DB_USER: openvisit_owner
```

In `.kamal/secrets`, add these lines (values come from the developer's `~/.zshrc`, whose source of truth is the password manager) and fix the stale comment on `POSTGRES_PASSWORD`:

```bash
# Password for the accessory Postgres container's superuser. Used only to
# administer the server (bin/provision_db_roles); never passed to the app.
POSTGRES_PASSWORD=$POSTGRES_PASSWORD

# The app's two database logins (Phase 2 Step 1): runtime for serving,
# owner for the migration step at container start (dropped before serving).
OPENVISIT_RUNTIME_DB_PASSWORD=$OPENVISIT_RUNTIME_DB_PASSWORD
OPENVISIT_OWNER_DB_PASSWORD=$OPENVISIT_OWNER_DB_PASSWORD
```

### 1.7 `/up` refuses to pass on an unsafe database role

New `app/models/database_role_check.rb`:

```ruby
# The deploy gate behind /up (Phase 2 Step 1). kamal-proxy only switches
# traffic to a new container whose /up returns 200, so a deploy connected as
# the wrong login never goes live and the old container keeps serving.
# Returns a list of problems; empty means safe.
module DatabaseRoleCheck
  def self.problems(connection = ActiveRecord::Base.connection)
    row = connection.select_one(<<~SQL)
      SELECT r.rolsuper, r.rolbypassrls,
             EXISTS (SELECT 1 FROM pg_tables
                      WHERE schemaname = 'public' AND tableowner = current_user) AS owns_tables,
             has_table_privilege('public.audit_entries', 'UPDATE')
               OR has_table_privilege('public.audit_entries', 'DELETE') AS audit_mutable
        FROM pg_roles r
       WHERE r.rolname = current_user
    SQL

    [].tap do |problems|
      problems << "superuser"     if row["rolsuper"]
      problems << "bypasses RLS"  if row["rolbypassrls"]
      problems << "owns tables (FORCE RLS is the only thing binding an owner)" if row["owns_tables"]
      problems << "can modify audit_entries" if row["audit_mutable"]
    end
  end
end
```

New `app/controllers/health_controller.rb`. It inherits **`ActionController::Base`**, not `ApplicationController`, because `allow_browser` would reject kamal-proxy's and the uptime monitor's non-browser user agents:

```ruby
# /up: boots, reaches the database, and is connected as a login that RLS
# binds. Used by kamal-proxy during deploys and by the uptime monitor.
class HealthController < ActionController::Base
  def show
    problems = DatabaseRoleCheck.problems
    if problems.empty?
      render plain: "ok"
    else
      Rails.logger.error("[health] unsafe database role: #{problems.join(", ")}")
      render plain: "unsafe database role", status: :service_unavailable
    end
  rescue ActiveRecord::ActiveRecordError
    render plain: "database unavailable", status: :service_unavailable
  end
end
```

Route: replace `get "up" => "rails/health#show", as: :rails_health_check` with `get "up" => "health#show", as: :rails_health_check`. Keep the name: `config.silence_healthcheck_path = "/up"` matches on the path.

### 1.8 The `System` audit actor

In `app/models/audit.rb`:

```ruby
module Audit
  # Non-user actor (Phase 2): operator tasks, the hold-expiry sweeper, the
  # email webhook — events no signed-in person caused. Actor vocabulary:
  #   "User"           — a signed-in staff member
  #   "BookingRequest" — an anonymous guest, identified by their request (Step 7)
  #   "System"         — this constant (actor_id 0)
  SYSTEM = :system

  def self.record(actor:, action:, subject: nil, metadata: {})
    actor_type, actor_id = actor == SYSTEM ? [ "System", 0 ] : [ actor.class.name, actor.id ]
    AuditEntry.create!(
      actor_type:, actor_id:,
      action:, subject_type: subject&.class&.name, subject_id: subject&.id,
      metadata:, occurred_at: Time.current
    )
  end
end
```

### 1.9 Tenant bootstrap — `TenantBootstrap` + `bin/rails tenants:bootstrap`

`app/models/tenant_bootstrap.rb` (a plain Ruby object, the same home as `Audit`):

```ruby
# Creates a clinic (tenant) and its first admin: the sanctioned replacement
# for the hand-typed console session Phase 1's exit used (Phase 2 Step 1).
# The admin gets the normal one-time invitation link: password, then TOTP
# enrollment on first sign-in. Nothing here ever handles a password.
class TenantBootstrap
  Result = Data.define(:tenant, :admin, :invitation_url)
  class Error < StandardError; end

  def self.call(subdomain:, name:, admin_email:)
    email = admin_email.to_s.strip.downcase
    # Staff sign-in is authenticate_by ACROSS tenants (users is the RLS
    # exemption), so an address already used at another clinic would make
    # sign-in ambiguous. Pre-tenant read of the exempt table: sanctioned.
    if ActsAsTenant.without_tenant { User.exists?(email_address: email) }
      raise Error, "#{email} already has a staff account at another clinic; use a distinct address"
    end

    tenant = admin = nil
    ActiveRecord::Base.transaction do
      tenant = Tenant.create!(subdomain:, name:)
      # Both tenant layers, exactly like ApplicationController#with_tenant:
      # audit_entries is RLS'd with FORCE.
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant) do
        admin = User.create!(email_address: email, role: "admin",
                             password: SecureRandom.base58(32), invited_at: Time.current)
        Audit.record(actor: Audit::SYSTEM, action: "tenant.bootstrapped", subject: tenant)
        Audit.record(actor: Audit::SYSTEM, action: "user.invited", subject: admin,
                     metadata: { role: "admin" })
      end
    end

    url = Rails.application.routes.url_helpers.edit_invitation_url(
      token: admin.generate_token_for(:invitation), **ActionMailer::Base.default_url_options
    )
    Result.new(tenant:, admin:, invitation_url: url)
  end
end
```

`lib/tasks/tenants.rake`:

```ruby
namespace :tenants do
  # Usage (names cannot contain commas — rake argument syntax):
  #   bin/rails 'tenants:bootstrap[clinic-c,Clinic C,owner@example.com]'
  # Production:
  #   bin/kamal app exec "bin/rails 'tenants:bootstrap[clinic-c,Clinic C,owner@example.com]'"
  desc "Create a tenant and its first admin; prints the one-time invitation link"
  task :bootstrap, %i[subdomain name admin_email] => :environment do |_task, args|
    result = TenantBootstrap.call(subdomain: args[:subdomain], name: args[:name],
                                  admin_email: args[:admin_email])
    puts "Created tenant #{result.tenant.subdomain} (id #{result.tenant.id})."
    puts "One-time invitation link for #{result.admin.email_address} (expires in 7 days):"
    puts result.invitation_url
  rescue TenantBootstrap::Error, ActiveRecord::RecordInvalid => e
    abort "Bootstrap refused: #{e.message}"
  end
end
```

The link is printed to the operator's terminal only. It reaches the clinic the same way Phase 1's admin-displayed links did. Step 6 switches this task to email it.

### 1.10 First run: a new clinic is guided, not 404'd

Today `Staff::CalendarController` and `Staff::AppointmentsController` call `Location.first!`, and the calendar calls `@practitioners.first!`. An empty tenant gets a 404.

- Add `resource :setup, only: :show` inside the staff scope (`setup_path`) and `Staff::SetupController#show` (all roles). It renders a checklist with three items, **Location**, **At least one bookable practitioner** and **At least one service**, each marked done or not. For admins each item links to its existing screen (`new_location_path`, `users_path`, `new_service_path`); everyone else sees "Ask your clinic's admin to finish setting up".
- In `Staff::CalendarController#show` and `Staff::AppointmentsController#set_location`, replace `Location.first!` with `Location.order(:id).first`, and `redirect_to setup_path, alert: "Finish setting up your clinic first."` when it's nil. The calendar also redirects there when `User.calendar_roster` is empty, instead of `first!` raising.
- The dashboard shows a "Finish setting up your clinic" link while any checklist item is incomplete.

### 1.11 Seeds become development-only, entirely

`db:prepare` loads seeds whenever it initializes a database (verified in `ActiveRecord::Tasks::DatabaseTasks#prepare_all`). Today the tenant- and location-creating parts of `db/seeds.rb` are **not** guarded, so staging's first boot (Step 2) would create "Clinic A (Dev)" and "Clinic B (Dev)". Wrap the whole file's body in `if Rails.env.development?` (or restructure so every block is under the guard) with a comment: deployed environments get tenants only through `tenants:bootstrap`.

### 1.12 Production cutover (developer-run, after the PR is reviewed)

Order matters. Provisioning first is safe for the running version: it still connects as `postgres`, which bypasses everything.

1. Generate two passwords (`openssl rand -base64 33 | tr -d '/+='`), store them in the password manager, and add `export OPENVISIT_OWNER_DB_PASSWORD=…` and `export OPENVISIT_RUNTIME_DB_PASSWORD=…` to `~/.zshrc`. Open a new shell.
2. Review the SQL, then provision:
   ```bash
   bin/provision_db_roles production | less
   bin/provision_db_roles production | ssh root@$OPENVISIT_PROD_HOST "docker exec -i -e OWNER_PW='$OPENVISIT_OWNER_DB_PASSWORD' -e RUNTIME_PW='$OPENVISIT_RUNTIME_DB_PASSWORD' openvisit-db psql -U postgres -v ON_ERROR_STOP=1"
   ```
3. Check: `ssh root@$OPENVISIT_PROD_HOST "docker exec openvisit-db psql -U postgres -c '\du' -c '\l'"`. Expect `openvisit_owner` with Bypass RLS, `openvisit_runtime` with no attributes, and the four `openvisit_production*` databases owned by `openvisit_owner` with no `=Tc/` (PUBLIC) entry in their access privileges.
4. Merge the PR, then deploy from the Mac: `LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 bin/kamal deploy`.
5. Verify:
   - `curl -s https://openvisit.ca/up` → `ok`
   - `bin/kamal app exec 'bin/rails runner "puts ActiveRecord::Base.connection.select_value(%q(SELECT current_user))"'` → `openvisit_runtime`
   - RLS is live in production for the first time: `bin/kamal dbc`, then `SELECT count(*) FROM patients;` → `0` (no tenant set: fail closed) and `SELECT count(*) FROM tenants;` → `2`
   - sign in as the clinic-a admin, open the calendar and a patient; the audit rows appear as before.
6. **No rollback for this deploy; fix forward.** If the new container fails `/up`, Kamal never switches traffic to it and the old one keeps serving. After the switch, `bin/kamal rollback` does **not** work: it boots the old image with the *current* `deploy.yml` env, which no longer carries `POSTGRES_PASSWORD`, so the old image can't log in. Production holds demo data only, so fix forward instead (or reset the database). *(Review fix, 2026-10-07.)*

### Specs to write

- `spec/bin/provision_db_roles_spec.rb`: run the script with `Open3.capture3` for `production` and `staging`. Assert the owner line contains `BYPASSRLS` and `NOSUPERUSER`; the runtime line contains `NOBYPASSRLS`; `REVOKE ALL ON DATABASE <db> FROM PUBLIC` appears for all four databases; `ALTER DEFAULT PRIVILEGES FOR ROLE <owner>` appears; the audit REVOKE appears; the output contains `:'owner_pw'` and no literal password. An unknown environment exits non-zero.
- `spec/config/production_config_spec.rb`: extend the probe to report `ActiveRecord::Base.configurations.configs_for(env_name: "production", name: "primary").configuration_hash[:username]` in a child process (a) with only the runtime variables set → `openvisit_runtime`, and (b) with `OPENVISIT_DB_ROLE=owner` and the owner variables set → `openvisit_owner`; (c) with `OPENVISIT_DB_ROLE=owner` but no owner variables → `nil` (fails closed).
- `spec/requests/health_spec.rb`: `GET /up` → 200 `ok` as the test runtime role; with `DatabaseRoleCheck.problems` stubbed to return `["superuser"]` → 503 and the body does not include the problem detail; with the check raising `ActiveRecord::ConnectionNotEstablished` → 503.
- `spec/models/database_role_check_spec.rb`: against the real test connection → `[]` (this complements the isolation meta-spec); with `select_one` stubbed per flag → each problem reported.
- `spec/models/audit_spec.rb`: `Audit.record(actor: Audit::SYSTEM, …)` writes `actor_type "System"`, `actor_id 0`.
- `spec/models/tenant_bootstrap_spec.rb`: creates tenant + admin (`invitation_pending?` true, role admin) + two audit entries with actor `System`, both visible under the new tenant's context; the returned URL's host is the mailer host and `User.find_by_token_for(:invitation, token)` finds the admin; a reserved or duplicate subdomain raises and leaves **no** tenant or user behind; an email already used at another tenant raises `TenantBootstrap::Error`.
- `spec/requests/staff_setup_spec.rb`: in a fresh tenant with no location, admin `GET /calendar` and `GET /appointments/new` → redirect to `/setup`; the setup page lists the missing items with links for an admin and the "ask your admin" text for reception; once a location and a bookable practitioner exist, `/calendar` renders 200.
- `spec/db/seeds_spec.rb`: `load Rails.root.join("db/seeds.rb")` in the test environment creates no tenants, users, or locations.

### Gotchas

- **`ALTER DEFAULT PRIVILEGES` must say `FOR ROLE <owner>`.** The script runs as `postgres`, but future tables are created by the owner's migrations. Without it, the next migration's new table has no runtime grant, and the first request touching it fails with `permission denied`.
- **The cache, queue and cable databases need the runtime grants too.** Forgetting them shows up at boot as Solid Queue failing with `permission denied for table solid_queue_processes`.
- **The owner has `BYPASSRLS` on purpose.** Data migrations then behave the same in dev (superuser) and production. App code never runs as the owner. If you see the owner login in anything but the entrypoint's `db:prepare` line, stop.
- **`bin/kamal console` holds the owner credentials in its environment.** The alias uses `--reuse` (`docker exec`), and `docker exec` inherits the container's configured environment, not the entrypoint's `unset`. `database.yml` still picks the runtime login. Never set `OPENVISIT_DB_ROLE` in a console. Accepted: console access already means full control.
- **A production console is now under RLS.** Reading tenant data in `bin/kamal console` needs both layers, the same shape as the seeds (`transaction` + `set_config` + `ActsAsTenant.with_tenant`). That's the point; don't add a bypass.
- Kamal needs `LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8` on the developer's Mac (SSHKit fails on US-ASCII), and after a reboot `ssh-add --apple-load-keychain`.

**Done when:**
- The full suite is green via `bin/rspec`, and CI is green.
- **Provisioning drill**, inside the dev container on a throwaway server: `docker run -d --name pg-drill --network <the compose network from docker network ls> -e POSTGRES_PASSWORD=drill postgres:17`; pipe `bin/provision_db_roles production`, then `staging`, into `docker exec -i -e OWNER_PW=o -e RUNTIME_PW=r pg-drill psql -U postgres -v ON_ERROR_STOP=1`. Then show:
  - loading `db/structure.sql` with `psql -f` as `openvisit_owner` into `openvisit_production` succeeds;
  - as `openvisit_runtime`, `CREATE TABLE x (id int)` fails, and `SELECT count(*) FROM patients` is 0;
  - `openvisit_staging_runtime` cannot connect to `openvisit_production` (`permission denied for database`);
  - re-running the script is a no-op without errors.

  Then `docker rm -f pg-drill`. This is a drill; don't commit anything.
- **Dev walkthrough:** `bin/rails 'tenants:bootstrap[clinic-c,Clinic C,admin@clinic-c.test]'` prints a link; opening it at `app.lvh.me:3000` sets a password, sign-in corrals into TOTP enrollment, and the dashboard shows the setup checklist; `/calendar` redirects to `/setup` until a location and a bookable practitioner exist.
- **Production:** provisioned, deployed, `/up` returns `ok`, `current_user` is `openvisit_runtime`, `patients` counts 0 with no tenant set, staff sign-in smoke passes. The developer pastes the outputs into the PR.

### Step 1 decisions (recorded during implementation, 2026-10-29)

- **The production config probe fakes the role check, inside its own process only** (developer decision). `spec/config/production_config_spec.rb` boots production in a child process with no database and sends it `GET /up` to check HSTS and that plain-HTTP `/up` isn't redirected. Once §1.7 made `/up` query the database, both checks got 503 (seen red). The probe now makes `DatabaseRoleCheck.problems` return `[]` in that process alone, so its 200 + HSTS and no-redirect assertions stay exactly as they were. The role check itself is proven against the real test database by `spec/models/database_role_check_spec.rb` and `spec/requests/health_spec.rb`.
- **Seeds are guarded by one top-level `return unless Rails.env.development?`** (§1.11 allowed "or restructure"). The three per-block `if Rails.env.development?` guards became redundant and were removed; their bodies are only un-indented (`git diff -w` shows the real change).
- **Specs beyond §1's list:** a regression guard that `/up` answers a user agent `allow_browser` would refuse (passes before and after; it pins the reason `HealthController` inherits `ActionController::Base`); a bootstrap rollback case where the tenant row exists and the admin then fails (the reserved/duplicate-subdomain cases fail before anything is written, so they cannot prove the transaction; a mutation drill removing the transaction turned this spec red); `spec/tasks/tenants_rake_spec.rb` for the task's printed link and readable refusals; and in `spec/db/seeds_spec.rb`, the "creates no clinics" case empties `tenants` first, since the fixtures already hold `clinic-a`/`clinic-b` and `find_or_create_by!` would otherwise pass vacuously.
- **Extended cutover drill (not committed):** beyond the gate's psql drill, the real production path was run against a throwaway `postgres:17`. The app first created everything as `postgres` (Phase 1's state), and `DatabaseRoleCheck.problems` flagged all four problems for that login. Then came provisioning, then `bin/docker-entrypoint ./bin/rails server` with `deploy.yml`'s variables. Every table in all four databases was handed to `openvisit_owner`; `/up` answered `ok`; every connection was `openvisit_runtime` (primary + queue); Solid Queue registered all its processes; the runtime login could not modify `audit_entries`; and Puma's environment held no owner variables.
- **Finding for Step 2, pre-existing (not caused by this step): a fresh environment's cache, queue and cable databases get no tables.** `config.active_record.schema_format = :sql` applies to every database, so on a fresh database `db:prepare` looks for `db/cache_structure.sql`, `db/queue_structure.sql` and `db/cable_structure.sql`. Only `db/*_schema.rb` exist, so it silently loads nothing, and Puma then dies at boot (`solid_queue_recurring_tasks` does not exist). This was reproduced both as `postgres` (old config) and as the new owner. Production is unaffected: its secondary tables date from its first boot, before the switch to `:sql` on 2026-07-06, and later boots only migrate. **Staging's first boot (§2.6) hits it**, so it needs fixing before or in Step 2. **Fixed by PR #48** (merged into this step's branch, 2026-10-29): `config/database.yml` sets `schema_format: ruby` on the cache, queue and cable databases (Rails 8.1's per-database key), so `db:prepare` loads the `db/*_schema.rb` files the Solid gems ship; the primary stays on `structure.sql`. `spec/db/schema_files_spec.rb` guards it.
- **Review fixes (2026-11-15, developer-approved).** Two changes:
  - **The `/up` gate also refuses a login that can TRUNCATE any table in `public`.** TRUNCATE is its own privilege and is not filtered by RLS, so on any table (`patients`, `audit_entries`, ...) one statement empties every clinic's rows. Neither provisioning nor `bin/setup_db_roles` ever grants it, so the gate stays green on a correctly provisioned login. A drill proved the query: granting TRUNCATE on `patients` in the test database made the role-check and `/up` specs fail (503), and revoking it made them pass. This closes the matching "Before real clinics" item.
  - **Staff email addresses are unique across all clinics, not only within one. This reverses Phase 0's per-tenant rule (Phase 0 guide, Step 7 note).** Sign-in looks a user up by email across clinics (`users` is the RLS exemption). `tenants:bootstrap` already refused an address used elsewhere, but an admin's invite form did not. So once two real clinics exist, the same address in both would send that person's sign-in to whichever row came first. The fix is a migration that swaps the `(tenant_id, email_address)` unique index for one on `email_address`, plus a global `uniqueness` validation on `User` (Rails' validator queries unscoped, so acts_as_tenant does not narrow it). When the clinic switcher (plan §4) lands, one person at two clinics will need a membership model, not a second `users` row. **Before deploying**, check the droplet for an existing cross-clinic duplicate, which would fail the migration at container start: `SELECT email_address, COUNT(*) FROM users GROUP BY 1 HAVING COUNT(*) > 1;`

---

## Step 2 — Staging, clinic onboarding, and monitoring

**Goal:** a staging environment on the droplet (its own Rails environment, databases, logins, credentials and hostnames), one written clinic-onboarding checklist, and error tracking plus uptime monitoring watching both environments, with the PHI scrubber proven by a spec.

### 2.1 Branch: `step/2-staging-and-monitoring`

### 2.2 The `staging` Rails environment

1. **Ignore per-environment credential keys first.** Add `/config/credentials/*.key` to `.gitignore`, next to `/config/master.key`, and commit that before anything else in this step. Today only `config/master.key` is ignored. (`bin/rails credentials:edit --environment staging` also appends the specific key itself when it first creates it. The glob is belt and braces: it covers every future environment at once and doesn't depend on that automatic edit being committed.)
2. `config/environments/staging.rb`:
   ```ruby
   # Staging is production-shaped (same image, same code paths) with its own
   # credentials, so its own secret_key_base and encryption keys (Phase 2
   # Step 2 guide decision), and its own hostnames.
   require_relative "production"

   Rails.application.configure do
     config.x.public_domain = "staging.openvisit.ca"
     config.action_mailer.default_url_options = { host: "app.staging.openvisit.ca", protocol: "https" }
     config.hosts = [ ".staging.openvisit.ca" ]
   end
   ```
3. Credentials: the developer runs `bin/rails credentials:edit --environment staging` (this creates `config/credentials/staging.yml.enc` and the ignored `config/credentials/staging.key`) and adds an `active_record_encryption` section generated by `bin/rails db:encryption:init`. Commit only the `.yml.enc`. Store the key in the password manager.
4. Every per-environment config file gets a `staging:` section mirroring `production:`:
   - `config/cable.yml`: copy the `production:` block as `staging:`.
   - `config/cache.yml`:
     ```yaml
     staging:
       database: cache
       <<: *default
     ```
   - `config/queue.yml`:
     ```yaml
     staging:
       <<: *default
     ```
   - `config/recurring.yml`: copy the `production:` block as `staging:` (Step 7 adds the sweeper to both).
5. `config/database.yml` gains a `staging:` section identical to `production:` except the four database names (`openvisit_staging`, `_cache`, `_queue`, `_cable`).
6. `config/environments/production.rb` gains `config.x.public_domain = "openvisit.ca"` and the Host-header allowlist:
   ```ruby
   # Host-header allowlist: the leading dot covers the apex and every
   # subdomain. /up is exempt — kamal-proxy's health check doesn't send a
   # public Host.
   config.hosts = [ ".openvisit.ca" ]
   config.host_authorization = { exclude: ->(request) { request.path == "/up" } }
   ```
   `staging.rb` overrides `config.hosts` (shown above) and inherits the `/up` exclusion.
7. Development and test set `config.x.public_domain = "lvh.me"`. Development also sets `config.x.public_port = 3000` and `config.x.public_protocol = "http"`; test sets protocol `"http"`. Production and staging set protocol `"https"`.
8. **Every `config.x` key gets a default in `config/application.rb`**, so each environment overrides a real value: `config.x.public_port = nil` (and, from Step 8, `config.x.pilot_notice = false`). An unset `config.x` key does **not** read as `nil`. It returns an empty `ActiveSupport::OrderedOptions`, which is truthy and survives `.compact`. Without the default, every URL built by `Hosts.url_options` in production, staging and test comes out as `https://host:{}/…` (verified on railties 8.1.4). *(Review fix, 2026-10-07.)*

### 2.3 `Hosts` — the one place absolute URLs get their host

`app/models/hosts.rb`:

```ruby
# Absolute URLs are built from configuration, never from request.host: the
# Host header is attacker-controlled, and a booking email with a forged host
# would be a phishing link sent under the clinic's name (Phase 2 guide decision).
module Hosts
  def self.domain = Rails.configuration.x.public_domain
  def self.staff  = "app.#{domain}"
  def self.clinic(tenant) = "#{tenant.subdomain}.#{domain}"

  # For url helpers: Hosts.url_options(Hosts.clinic(tenant))
  def self.url_options(host)
    # public_port is nil outside development only because config/application.rb
    # declares it (§2.2 item 8): an UNSET config.x key is an empty
    # OrderedOptions, which .compact keeps and the URL renders as ":{}".
    { host:, protocol: Rails.configuration.x.public_protocol,
      port: Rails.configuration.x.public_port }.compact
  end
end
```

Add `"staging"` to `Tenant::RESERVED`, so no tenant can ever claim the label staging uses.

The router needs no change. `app.staging.openvisit.ca` has first subdomain label `app`, and `clinic-a.staging.openvisit.ca` has `clinic-a`. Both route correctly because routing reads only the **first** label, a property Phase 0 chose deliberately.

### 2.4 `config/deploy.staging.yml`

Kamal deep-merges `config/deploy.<destination>.yml` over `config/deploy.yml` (verified in Kamal 2.12's `Configuration.load_raw_config`). **Hash keys merge; arrays are replaced wholesale.**

```yaml
# Staging: bin/kamal deploy -d staging (merged over config/deploy.yml).
#
# A distinct service name keeps every staging container, the Kamal lock and
# the accessory name separate from production's. Without it, the db
# accessory would be named openvisit-db in both destinations, and
# `kamal accessory …` or `kamal remove` with -d staging would act on
# PRODUCTION's database container.
service: openvisit-staging

proxy:
  hosts:                      # replaces production's list (arrays don't merge)
    - app.staging.openvisit.ca
    - clinic-a.staging.openvisit.ca
    - clinic-b.staging.openvisit.ca

env:
  secret:                     # replaces production's list
    - RAILS_MASTER_KEY
    - OPENVISIT_RUNTIME_DB_PASSWORD
    - OPENVISIT_OWNER_DB_PASSWORD
  clear:                      # merges over production's clear env
    RAILS_ENV: staging
    OPENVISIT_RUNTIME_DB_USER: openvisit_staging_runtime
    OPENVISIT_OWNER_DB_USER: openvisit_staging_owner
    # DB_HOST stays openvisit-db: staging shares production's Postgres
    # SERVER (decision 11) with its own databases and logins.

volumes:
  - "openvisit_staging_storage:/rails/storage"

# Staging never boots its own database: it uses openvisit-db. This override
# only guarantees that an accidental `kamal setup -d staging` creates an
# isolated, empty container instead of colliding with production's port.
accessories:
  db:
    port: "127.0.0.1:5433:5432"
```

**Never run `bin/kamal setup -d staging`, `bin/kamal remove -d staging`, or `bin/kamal remove` at all.** First deploy and every later one is `bin/kamal deploy -d staging`; Docker and kamal-proxy already run on the host.

### 2.5 Secrets split across files

Kamal 2.12 reads `.kamal/secrets-common` plus **either** `.kamal/secrets` (no destination) **or** `.kamal/secrets.<destination>` (verified in `Kamal::Secrets#secrets_filenames`). With `-d staging`, `.kamal/secrets` is never read.

- `.kamal/secrets-common`: `KAMAL_REGISTRY_PASSWORD=$KAMAL_REGISTRY_PASSWORD` (moved here from `.kamal/secrets`).
- `.kamal/secrets` (production): `RAILS_MASTER_KEY=$(cat config/master.key)`, `POSTGRES_PASSWORD`, and the two production login passwords from Step 1.
- `.kamal/secrets.staging`:
  ```bash
  RAILS_MASTER_KEY=$(cat config/credentials/staging.key)
  OPENVISIT_RUNTIME_DB_PASSWORD=$OPENVISIT_STAGING_RUNTIME_DB_PASSWORD
  OPENVISIT_OWNER_DB_PASSWORD=$OPENVISIT_STAGING_OWNER_DB_PASSWORD
  POSTGRES_PASSWORD=$OPENVISIT_STAGING_DB_SUPERUSER_PASSWORD   # only for the never-booted accessory override
  ```

All three files contain only references, never values. Check before committing.

### 2.6 Bring staging up (developer-run)

1. **DNS:** `dig +short app.staging.openvisit.ca clinic-a.staging.openvisit.ca` must print the droplet IP. A `*.openvisit.ca` wildcard record also answers multi-label names as long as no `staging.openvisit.ca` record exists (DNS wildcards, unlike TLS wildcards, aren't limited to one label). If they don't resolve, add `*.staging.openvisit.ca A $OPENVISIT_PROD_HOST`.
2. Passwords for the two staging logins → password manager → `~/.zshrc` (`OPENVISIT_STAGING_OWNER_DB_PASSWORD`, `OPENVISIT_STAGING_RUNTIME_DB_PASSWORD`). Provision: `bin/provision_db_roles staging | ssh root@$OPENVISIT_PROD_HOST "docker exec -i -e OWNER_PW='$OPENVISIT_STAGING_OWNER_DB_PASSWORD' -e RUNTIME_PW='$OPENVISIT_STAGING_RUNTIME_DB_PASSWORD' openvisit-db psql -U postgres -v ON_ERROR_STOP=1"`.
3. `LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 bin/kamal deploy -d staging`. The first boot's `db:prepare` finds empty databases, loads `structure.sql` and the Solid schemas as the staging owner, and loads (now empty, Step 1) seeds.
4. Bootstrap the two staging tenants (distinct admin emails, e.g. plus-addresses):
   `bin/kamal app exec -d staging "bin/rails 'tenants:bootstrap[clinic-a,Clinic A (Staging),<you>+staging-a@gmail.com]'"`, and the same for `clinic-b`.
5. Verify: `curl -s https://app.staging.openvisit.ca/up` → `ok`; sign in to each staging tenant through its invitation link.

### 2.7 The clinic-onboarding checklist — `docs/operations-runbook.md`

Create the runbook. This is the first ops document; later steps append to it. Sections:

- **Deploying:** production (`bin/kamal deploy`) and staging (`bin/kamal deploy -d staging`), the LANG prefix, the `ssh-add --apple-load-keychain` note, and the commands that must never be run (§2.4).
- **Database logins:** what `bin/provision_db_roles` does, when to re-run it (any new environment; never needed for new tables, because default privileges cover them), and that the entrypoint owns migrations.
- **Onboarding a clinic** (production; staging is the same with `-d staging` and `.staging.` hosts):
  1. Pick the subdomain: lowercase letters, digits and hyphens; not reserved (`Tenant::RESERVED`); not already taken.
  2. Confirm DNS resolves `<sub>.openvisit.ca` to the droplet.
  3. Open a `chore/onboard-<sub>` PR that appends `- <sub>.openvisit.ca` to `proxy.hosts` in `config/deploy.yml`. The developer merges and deploys. kamal-proxy obtains the certificate on the first HTTPS request.
  4. `bin/kamal app exec "bin/rails 'tenants:bootstrap[<sub>,<Clinic name>,<admin email>]'"`. The admin email must not be used at any other clinic.
  5. Get the invitation link to the clinic admin (emailed automatically from Step 6 on).
  6. The admin signs in, enrolls TOTP, and works through the setup checklist: location, bookable practitioners, services, and (from Step 3) working hours.
  7. Add `https://<sub>.openvisit.ca/up` to the uptime monitor.
- **Monitoring and alerts:** where Sentry and uptime alerts go, and how to send a test event (§2.8–2.9).

### 2.8 Error tracking — Sentry

Gemfile (default group): `gem "sentry-ruby"` and `gem "sentry-rails"`.

`app/models/sentry_config.rb` holds the settings in one place, shared by the initializer and the spec, so the spec proves the real configuration:

```ruby
# Sentry settings (plan §5, Phase 2 decision 9). PHI must never reach
# Sentry: send_default_pii stays false, request bodies, cookies, query
# strings and exception messages are dropped, local variables and
# breadcrumbs are off, and before_send scrubs URL tokens and what remains.
module SentryConfig
  def self.apply(config)
    config.environment            = Rails.env
    config.send_default_pii       = false
    config.include_local_variables = false   # locals routinely hold decrypted PHI
    config.breadcrumbs_logger     = []       # SQL/log breadcrumbs can carry values
    config.traces_sample_rate     = 0.0      # no performance tracing in Phase 2
    config.before_send            = ->(event, _hint) { SentryScrubber.scrub(event) }
  end
end
```

`app/models/sentry_scrubber.rb`:

```ruby
# Last line of defense before an event leaves the app (plan §5).
#
# Exception messages are DROPPED, not redacted: PHI rides inside them
# (library errors, Postgres DETAIL lines echoing row values), and no pattern
# can reliably find a patient's name in free text. Sentry keeps the
# exception class and the backtrace; the full message stays in the server's
# own log, found by the event's timestamp and class.
#
# URL path segments of 20+ characters are replaced too: ids are short, while
# every token this app puts in a path is long (invitation, password reset,
# booking confirmation and cancellation). A token in Sentry is a working
# link in a third party's hands.
module SentryScrubber
  EMAIL  = /[^\s@<>"']+@[^\s@<>"']+\.[a-z]{2,}/i
  DATE   = /\b\d{4}-\d{2}-\d{2}\b/              # ISO dates, dates of birth included
  PHONE  = /(?:\+?\d[\s().-]*){7,}/
  TOKEN_SEGMENT = %r{[^/]{20,}}

  def self.scrub(event)
    if (request = event.request)
      request.data = nil
      request.cookies = nil
      request.query_string = nil
      request.url = scrub_url(request.url)
      request.headers = request.headers.to_h.slice("Host", "User-Agent", "Content-Type")
    end
    event.user = {}
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    event.extra = filter.filter(event.extra.to_h)
    event.contexts = filter.filter(event.contexts.to_h)
    event.exception&.values&.each { |value| value.value = "[message removed]" }
    # capture_message text is written in our code, so it's kept, but still
    # redacted in case someone interpolates a value into it.
    event.message = redact(event.message) if event.respond_to?(:message) && event.message.is_a?(String)
    event
  end

  # Path only: the host must survive (a bare "/[^/]{20,}" would eat it).
  def self.scrub_url(url)
    uri = URI.parse(url.to_s)
    uri.query = nil
    uri.fragment = nil
    uri.path = uri.path.gsub(TOKEN_SEGMENT, "REDACTED")
    uri.to_s
  rescue URI::Error
    nil
  end

  def self.redact(text)
    return text if text.nil?
    text.to_s.gsub(EMAIL, "[EMAIL]").gsub(DATE, "[DATE]").gsub(PHONE, "[NUMBER]")
  end
end
```

`scrub_url` was checked on the installed Ruby: a 43-character booking token and a signed invitation token both become `REDACTED`, `/patients/12/edit` is untouched, and the host is kept. *(Review fix, 2026-10-07: the first draft regex-redacted exception messages, which left names like "Jane Doe" in place and could not pass its own spec.)*

> The attribute names above (`event.request.data`, `exception.values[].value`, and so on) match sentry-ruby 5.x's event interfaces. Verify them against the installed gem's `Sentry::RequestInterface` / `Sentry::SingleExceptionInterface` before relying on them. The spec below is what proves the scrubber, not this snippet.

`config/initializers/sentry.rb`:

```ruby
# Off unless a DSN is configured: dev, test and CI never send events.
if ENV["SENTRY_DSN"].present?
  Sentry.init do |config|
    config.dsn = ENV["SENTRY_DSN"]
    SentryConfig.apply(config)
  end
end
```

Add `SENTRY_DSN` to `env.secret` in `deploy.yml` (and the staging list) and to `.kamal/secrets` / `.kamal/secrets.staging`. One Sentry project serves both environments, separated by `environment`.

### 2.9 Uptime monitoring

The developer creates one HTTP monitor per served host, checking `/up` for status 200 and the body `ok` every 1–3 minutes:

- production: `openvisit.ca`, `app.openvisit.ca`, `clinic-a.openvisit.ca`, `clinic-b.openvisit.ca`
- staging: `app.staging.openvisit.ca`, `clinic-a.staging.openvisit.ca`, `clinic-b.staging.openvisit.ca`

Turn on SSL certificate-expiry alerts (≥ 14 days warning) for every host. Per-host certificates renew independently, which is exactly why each host is monitored separately. Alerts go to the developer's email (and phone, if the service offers it). Since Step 1, `/up` also fails on a database outage or an unsafe role, so a red monitor means "can't serve correctly", not just "process down".

### 2.10 Verify the real client IP reaches Rails (needed by Step 5)

rack-attack throttles by client IP. With `ssl: true`, kamal-proxy does **not** forward client-supplied `X-Forwarded-For`; it sets its own (Kamal 2.12 proxy docs). Thruster then forwards to Puma, and Rack trusts private-range proxies. On staging, the developer runs `curl -s https://clinic-a.staging.openvisit.ca/ -o /dev/null` and then `bin/kamal app logs -d staging | grep 'Started GET "/"'`. The logged `for <ip>` must be the developer's public IP, not a `172.x` Docker address. Also run `curl -H 'X-Forwarded-For: 1.2.3.4' …`: the logged IP must still be the real one. Record the result in the PR. If it's wrong, stop. Step 5's throttles would treat every visitor as one client.

### Specs to write

- `spec/config/production_config_spec.rb`: add a staging probe (same child-process approach, `RAILS_ENV=staging`). Assert HSTS is host-only, `/up` over plain HTTP is 200, and the mailer host is `app.staging.openvisit.ca`. For both environments, a request with `Host: evil.example` gets 403 (blocked host), and `/up` with an arbitrary Host header still gets 200. The staging probe needs staging credentials to boot; if they can't be present in CI (keyless by design), boot it with `SECRET_KEY_BASE_DUMMY=1` exactly like the production probe.
- `spec/models/hosts_spec.rb`: in test, `Hosts.staff == "app.lvh.me"`, `Hosts.clinic(tenant) == "clinic-a.lvh.me"`, and `Hosts.url_options(Hosts.staff)` **equals exactly** `{ host: "app.lvh.me", protocol: "http" }` (no `:port` key). Also build one real URL with it and assert the full string, e.g. `"http://app.lvh.me/"`. That is what catches the `:{}` port.
- `spec/models/tenant_spec.rb`: `staging` is reserved.
- `spec/models/sentry_scrubber_spec.rb`, which is the decision-9 proof. Initialize Sentry in the spec with a dummy DSN and `SentryConfig.apply` (use `Sentry::TestHelper`'s `setup_sentry_test` / `sentry_events` / `teardown_sentry_test` if the installed version provides them; otherwise a `Sentry::DummyTransport`). Then:
  1. Capture an exception whose message contains `Jane Doe jane.doe@example.com 1984-03-07 416-555-0142`, plus a Postgres-style `DETAIL: Failing row contains (…)`.
  2. Capture an event carrying a Rack env for `POST /patients?q=Doe` with form params `first_name=Jane` and a session cookie.
  3. Capture an exception raised while handling `GET /confirmations/<SecureRandom.urlsafe_base64(32)>` on a clinic host.
  4. Serialize each outgoing event (`event.to_hash.to_json`) and assert it contains none of `Jane`, `Doe`, `jane.doe@example.com`, `1984-03-07`, `416-555-0142`, the query string, the cookie value, or the token. Assert it **does** still contain the exception class name, the clinic host, and `/confirmations/REDACTED`, so the event stays useful.

### Gotchas

- **Destination arrays replace.** If `deploy.staging.yml` lists `env.secret`, it must list every secret staging needs. The same goes for `proxy.hosts`.
- **`.kamal/secrets` is invisible to `-d staging`.** A secret missing from `.kamal/secrets.staging` fails with "Secret … not found".
- **The volume name must differ** (`openvisit_staging_storage`). The default `openvisit_storage` named volume would be shared with production.
- **Staging shares production's database server,** so production's `max_connections` (Postgres default 100) is shared. Each app container holds roughly 3 Puma threads plus 3 Solid Queue threads, each with a pool per database: well under the limit, but don't raise `RAILS_MAX_THREADS` casually.
- **Staging lives in the SES sandbox** until the production-access request clears. From Step 6, staging can only email verified addresses (verify the developer's plus-addresses individually).
- **Never put PHI in a Sentry tag or context** (`Sentry.set_context`, `set_tags`). There is no reason to call either in Phase 2.

**Done when:**
- The full suite is green, the scrubber spec included, and CI is green.
- Staging serves `app.` and both clinic hosts over valid TLS. `/up` is `ok` on every production and staging host.
- Both staging tenants were bootstrapped through the task.
- The client-IP check (§2.10) passes.
- A test event from **staging** (`bin/kamal app exec -d staging 'bin/rails runner "Sentry.capture_message(%q(staging test event))"'`) and one from **production** both arrive in Sentry under the right environment.
- An uptime alert fires and clears: `bin/kamal app stop -d staging` → alert within the check interval → `bin/kamal app boot -d staging` → recovery.
- `docs/operations-runbook.md` exists with the onboarding checklist.
- The PR body records the evidence (screenshots or outputs are fine).

---

## Step 3 — Working hours and booking settings: the engine's inputs

**Goal:** weekly working hours (effective-dated, several blocks per day, stored as local wall-clock minutes) and dated exceptions, one resolver that turns them into concrete working windows, a minimal editor, the tenant booking-settings form, and working-hours shading on the staff calendar as the visible DST check.

### 3.1 Branch: `step/3-working-hours-and-settings`

### 3.2 Migrations

**Shift rules** (tenant-scoped):

```ruby
class CreateShiftRules < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :shift_rules do |t|
      t.references :resource, null: false, foreign_key: true   # the bookable unit (rooms later, no schema change)
      t.references :location, null: false, foreign_key: true
      t.integer :weekday,      null: false   # 0 = Sunday … 6 = Saturday (Ruby's Date#wday)
      t.integer :start_minute, null: false   # minutes after LOCAL midnight, wall clock
      t.integer :end_minute,   null: false   # exclusive
      t.date :effective_from,  null: false
      t.date :effective_until                # inclusive; NULL = open-ended
      t.timestamps
    end
    add_tenant_scoping :shift_rules
    add_check_constraint :shift_rules, "weekday BETWEEN 0 AND 6", name: "shift_rule_weekday_valid"
    add_check_constraint :shift_rules,
      "start_minute >= 0 AND end_minute <= 1440 AND start_minute < end_minute", name: "shift_rule_minutes_valid"
    add_check_constraint :shift_rules,
      "effective_until IS NULL OR effective_until >= effective_from", name: "shift_rule_dates_valid"
  end
end
```

**No overlapping blocks, by constraint.** This is a separate migration, the same shape as Phase 1's reservation constraint:

```ruby
class AddNoOverlapConstraintToShiftRules < ActiveRecord::Migration[8.1]
  # One resource can't work two overlapping blocks on the same weekday in
  # overlapping effective periods — at ANY location (nobody works two places
  # at once). int4range is half-open, so 09:00–12:00 and 12:00–17:00 touch
  # without conflicting; daterange '[]' with a NULL upper bound is open-ended.
  def up
    execute <<~SQL
      ALTER TABLE shift_rules
        ADD CONSTRAINT no_overlapping_shift_rules
        EXCLUDE USING gist (
          resource_id WITH =,
          weekday WITH =,
          daterange(effective_from, effective_until, '[]') WITH &&,
          int4range(start_minute, end_minute) WITH &&
        );
    SQL
  end

  def down
    execute "ALTER TABLE shift_rules DROP CONSTRAINT no_overlapping_shift_rules;"
  end
end
```

**Shift exceptions** (tenant-scoped). There is no free-text note column, deliberately: an open text field on a staff schedule invites "seeing Mrs. X at home", which is PHI in an unencrypted column (the decision-7 reasoning applies here too).

```ruby
create_table :shift_exceptions do |t|
  t.references :resource, null: false, foreign_key: true
  t.references :location, foreign_key: true   # required for 'available'; NULL on 'unavailable' = every location
  t.date    :occurs_on, null: false            # the LOCAL civil date
  t.string  :kind,      null: false            # available | unavailable
  t.integer :start_minute                      # both NULL = the whole day (unavailable only)
  t.integer :end_minute
  t.timestamps
end
add_tenant_scoping :shift_exceptions
add_index :shift_exceptions, %i[resource_id occurs_on]
add_check_constraint :shift_exceptions, "kind IN ('available','unavailable')", name: "shift_exception_kind_valid"
add_check_constraint :shift_exceptions,
  "(start_minute IS NULL AND end_minute IS NULL) OR " \
  "(start_minute >= 0 AND end_minute <= 1440 AND start_minute < end_minute)", name: "shift_exception_minutes_valid"
add_check_constraint :shift_exceptions,
  "kind = 'unavailable' OR (start_minute IS NOT NULL AND location_id IS NOT NULL)", name: "shift_exception_available_shape"
```

Run `bin/migrate`, then `bin/prepare_test`.

### 3.3 Models

```ruby
class ShiftRule < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :resource
  belongs_to :location

  validates :weekday, inclusion: { in: 0..6 }
  validates :start_minute, :end_minute, numericality: { only_integer: true, in: 0..1440 }
  validate { errors.add(:end_minute, "must be after the start") if start_minute && end_minute && end_minute <= start_minute }

  scope :effective_between, ->(from, to) {
    where("effective_from <= ? AND (effective_until IS NULL OR effective_until >= ?)", to, from)
  }

  def effective_on?(date) = effective_from <= date && (effective_until.nil? || effective_until >= date)
end

class ShiftException < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :resource
  belongs_to :location, optional: true

  enum :kind, %w[available unavailable].index_by(&:itself)
  validates :occurs_on, presence: true
  validates :location, presence: true, if: :available?
  validates :start_minute, :end_minute, presence: true, if: :available?

  def whole_day? = start_minute.nil?
end
```

Add `has_many :shift_rules` and `has_many :shift_exceptions` to `Resource`.

### 3.4 `WeeklySchedule` — the one write path for weekly hours

`app/models/weekly_schedule.rb`:

```ruby
# "These are X's hours at this location from <date> on" (Phase 2 Step 3).
# Rules already in effect are end-dated the day before; rules that would
# only start on/after the date are replaced. History is never rewritten,
# so past availability stays explainable. Overlap is refused by the
# no_overlapping_shift_rules constraint (the constraint IS the check).
class WeeklySchedule
  Block = Data.define(:weekday, :start_minute, :end_minute)
  class Overlap < StandardError; end
  class PastDate < StandardError; end

  def self.replace!(resource:, location:, effective_from:, blocks:)
    today = Time.current.in_time_zone(location.tz).to_date
    raise PastDate, "hours can only change from today onwards" if effective_from < today

    ShiftRule.transaction(requires_new: true) do
      rules = ShiftRule.where(resource:, location:)
      rules.where("effective_from >= ?", effective_from).delete_all
      rules.where("effective_from < ?", effective_from)
           .where("effective_until IS NULL OR effective_until >= ?", effective_from)
           .update_all(effective_until: effective_from - 1, updated_at: Time.current)
      blocks.each do |block|
        ShiftRule.create!(resource:, location:, effective_from:, weekday: block.weekday,
                          start_minute: block.start_minute, end_minute: block.end_minute)
      end
    end
  rescue ActiveRecord::StatementInvalid => e
    raise Overlap, "these hours overlap each other or this practitioner's hours at another location" if e.cause.is_a?(PG::ExclusionViolation)
    raise
  end
end
```

The `requires_new: true` savepoint is the Phase 1 Step 7 lesson: staff controllers run inside `with_tenant_transaction`, and a constraint violation must abort only this savepoint so the form can re-render.

### 3.5 `WorkingHours` — one resolver for the engine and the calendar

`app/models/working_hours.rb`:

```ruby
# Resolves weekly rules + dated exceptions into concrete working windows —
# half-open Time ranges (instants) — per LOCAL civil date (Phase 2 Step 3).
# Breaks are simply the gaps between blocks (decision 3). The Step 4
# availability engine and the calendar shading both read this, so they can
# never disagree. Two queries per call, whatever the date span.
class WorkingHours
  # => { Date => [Time...Time, ...] } sorted, merged, non-overlapping
  def self.windows(resource:, location:, dates:)
    dates = dates.to_a
    return {} if dates.empty?

    rules = ShiftRule.where(resource:, location:).effective_between(dates.first, dates.last).to_a
    exceptions = ShiftException.where(resource:, occurs_on: dates.first..dates.last)
                               .where(location_id: [ nil, location.id ]).to_a
    zone = location.tz

    dates.index_with do |date|
      minutes = rules.select { |r| r.weekday == date.wday && r.effective_on?(date) }
                     .map { |r| r.start_minute...r.end_minute }
      todays = exceptions.select { |e| e.occurs_on == date }
      minutes += todays.select(&:available?).map { |e| e.start_minute...e.end_minute }
      todays.select(&:unavailable?).each do |e|
        minutes = subtract(minutes, e.whole_day? ? (0...1440) : (e.start_minute...e.end_minute))
      end
      merge(minutes).map { |r| instant(zone, date, r.begin)...instant(zone, date, r.end) }
    end
  end

  # Wall clock → instant through the ZONE, never midnight + N.minutes: on a
  # DST day, midnight + 9 hours is not 09:00. 1440 means the next local
  # midnight. Nonexistent times (02:30 on spring-forward) roll forward and
  # ambiguous ones (01:30 on fall-back) take the first occurrence —
  # ActiveSupport's behavior, accepted (clinic hours don't live there).
  def self.instant(zone, date, minute)
    return zone.local((date + 1).year, (date + 1).month, (date + 1).day) if minute == 1440
    zone.local(date.year, date.month, date.day, minute / 60, minute % 60)
  end

  def self.merge(ranges)
    ranges.sort_by(&:begin).each_with_object([]) do |r, out|
      if out.any? && r.begin <= out.last.end
        out[-1] = out.last.begin...[ out.last.end, r.end ].max
      else
        out << r
      end
    end
  end

  def self.subtract(ranges, cut)
    ranges.flat_map do |r|
      next [ r ] if cut.end <= r.begin || cut.begin >= r.end
      [ (r.begin...cut.begin if cut.begin > r.begin), (cut.end...r.end if cut.end < r.end) ].compact
    end
  end
  private_class_method :instant, :merge, :subtract
end
```

### 3.6 Editors (admin-only, plain HTML, no Stimulus)

Routes, nested under the existing `resources :users` in the staff scope:

```ruby
resources :users, only: %i[ index new create ] do
  resource :two_factor_reset, only: :create
  resource :working_hours, only: %i[ edit update ]
  resources :shift_exceptions, only: %i[ create destroy ], shallow: true
  # … existing member routes …
end
resource :booking_settings, only: %i[ edit update ]
```

- **`Staff::WorkingHoursController`** (`before_action :require_admin`): look up `@user = User.booking_candidates.find(params[:user_id])` and `@resource = Resource.active.practitioner.find_by!(user: @user)` (`.active`, or a user removed from booking still resolves). A non-bookable user 404s; the page says "make them bookable first" via the users list. Use `@location = Location.order(:id).first`.
  - `edit` shows seven weekday rows (Monday first, matching the calendar), each with up to three start/end pairs (`<input type="time" step="900">`), prefilled from the rules effective today. Below that, an "Effective from" date (default today, local) and a list of upcoming (future-dated) rules and exceptions.
  - `update` parses `params[:blocks]` (shape `blocks[<wday>][][start]` / `[end]`, `"HH:MM"`), drops blank pairs, converts to minutes, builds `WeeklySchedule::Block`s and calls `WeeklySchedule.replace!`. `Overlap` and `PastDate` re-render 422 with the message beside the form.
- **`Staff::ShiftExceptionsController`** (admin): `create` takes date, kind (offered as "Day off", "Out part of the day", "Extra hours"; the first two map to `unavailable`, the third to `available` with the location set) and times; `destroy` removes one. No edit: delete and re-add. Foreign or out-of-scope ids 404.
- The **users index** gets a "Working hours" link next to each bookable user.
- **`Staff::BookingSettingsController`** (admin): `edit`/`update` on **`@current_tenant`** only, never a tenant looked up from params. It exposes the four Phase 1 columns with help text: minimum notice before an online booking (minutes), how far ahead patients can book (days), cancellation window (hours), slot granularity (minutes). The service form's collapsed "Advanced (online booking — not yet active)" section is relabelled "Online booking" and each override field shows "blank = clinic default (X)".

Tenant validations (also mirrored on the service overrides with `allow_nil: true`):

```ruby
validates :min_lead_time_minutes, numericality: { only_integer: true, in: 0..(14 * 24 * 60) }
validates :booking_horizon_days, numericality: { only_integer: true, in: 1..365 }
validates :cancellation_window_hours, numericality: { only_integer: true, in: 0..(14 * 24) }
validates :slot_granularity_minutes, inclusion: { in: [ 5, 10, 15, 20, 30, 60 ] }
```

Working hours, exceptions and booking settings are **not patient data: no `Audit.record`**. Say so in a controller comment, as the services controller does.

### 3.7 Calendar shading

In `Staff::CalendarController#show`, after resolving `resource`: `@working_windows = WorkingHours.windows(resource:, location: @location, dates: @days)`. Pass it to the `_day` partial. Each slot row gets class `working` when the slot's start instant is inside one of that day's windows, else `off`. Build the slot instant with `zone.local(day.year, day.month, day.day, minutes / 60, minutes % 60)`, the same rule as `WorkingHours.instant`. Style `.slot.off` as a light grey in `app/assets/stylesheets/calendar.css`. Appointments outside working hours still render normally; staff bookings there are legal (decision 4).

### 3.8 Seeds

Development only, idempotent (`find_or_create_by!` on `resource, location, weekday, start_minute`), `effective_from: Date.new(2026, 1, 1)`. The hours cover the existing seeded weekday appointments, with lunch gaps where the seeds book nothing:

| Persona | Monday–Friday blocks |
|---|---|
| admin | 08:30–13:00, 14:00–17:30 |
| practitioner | 09:00–12:00, 13:00–17:00 |
| practitioner2 | 08:00–12:00, 13:00–17:00 |
| practitioner3 | 09:00–11:30, 14:30–17:00 |

No seeded exceptions yet. Exception dates relative to "today" would drift on every re-run (the Phase 1 Step 6 seeds lesson); Step 9 adds fixed-date ones.

### Specs to write

- `spec/isolation/shift_rule_isolation_spec.rb`, `spec/isolation/shift_exception_isolation_spec.rb`: the shared example, with resource + location + user built explicitly under the same tenant.
- `spec/models/shift_rule_spec.rb`, which includes **the constraint attacked bare**, Phase 1 Step 4 style (each expected rejection wrapped in `transaction(requires_new: true)`, expecting `ActiveRecord::StatementInvalid` whose `cause` is `PG::ExclusionViolation`):
  - overlapping blocks, same resource, weekday and period → rejected;
  - touching blocks (12:00 end / 12:00 start) → accepted;
  - different weekday → accepted;
  - non-overlapping effective periods → accepted;
  - overlap at a **different location** → rejected;
  - a different resource → accepted;
  - an open-ended rule versus a later-dated rule on the same block → rejected.
- `spec/models/weekly_schedule_spec.rb`:
  - replacing from a future date end-dates current rules the day before and keeps them;
  - rules starting on/after the date are deleted;
  - a past date raises `PastDate`;
  - overlapping submitted blocks raise `Overlap` **and** leave the previous rules untouched (atomic).
- `spec/models/working_hours_spec.rb`, the DST heart of the step. Use a Toronto location with a Monday 09:00–17:00 rule:
  - 2026-03-02 → `14:00Z…22:00Z` (EST);
  - 2026-03-09, the Monday after spring-forward → `13:00Z…21:00Z` (EDT);
  - a Sunday 09:00–12:00 rule on 2026-03-08 → `13:00Z…16:00Z`, and on 2026-11-01 → `14:00Z…17:00Z`;
  - two blocks produce two windows (the break is the gap);
  - whole-day unavailable → `[]`;
  - a partial unavailable splits a window in two;
  - an available exception adds a window and merges with an adjacent rule;
  - an exception for another location is ignored;
  - a rule outside its effective range is ignored;
  - a Vancouver location returns the same wall clock three hours later in UTC;
  - the query count is identical for a 1-day and a 14-day span.
- Request specs: booking settings (admin edit/update, invalid granularity 422, practitioner/reception redirected, clinic B's tenant row unchanged after clinic A's admin saves); working hours (admin saves and sees the rules, overlap 422 with the message, foreign user 404, non-bookable user 404); exceptions (create/destroy, a foreign exception id 404).
- `spec/requests/staff_calendar_spec.rb`: on a seeded Monday, rows from 09:00 to 16:45 carry `working` and 08:45 and 17:00 carry `off` (assert via Nokogiri on the slot labels); the same check on 2026-03-09 and 2026-11-02 proves the shading didn't move an hour across DST.

### Gotchas

- **Never convert wall-clock minutes with `midnight + minutes`.** Always `zone.local(y, m, d, h, min)`. A spec on a DST date is the only thing that catches the mistake.
- `Date#wday` is Sunday = 0. The editor displays Monday first; map carefully, and spec a Sunday rule.
- `delete_all` / `update_all` inside `WeeklySchedule` run under both tenant layers (the controller's `with_tenant_transaction`). Never call `WeeklySchedule.replace!` from a job or console without them.
- The exclusion constraint spans locations on purpose. The error message must say "or at another location", or admins will be baffled when a clean-looking form is refused.
- `<input type="time">` can't express 24:00. A block ending at midnight isn't supported in Phase 2; say so in the form hint.

**Done when:** the suite is green including the constraint and DST specs; `\d shift_rules` shows forced RLS, the policy and `no_overlapping_shift_rules`; drill: drop the constraint in a scratch test-DB session → the overlap specs go red → `bin/prepare_test` restores; dev walkthrough: set a practitioner's hours with a lunch gap, add a day off and an extra Saturday, and see the calendar shade correctly, including the weeks of 2026-03-08 and 2026-11-01; booking settings save; CI green.

---

## Step 4 — Availability engine (UI-free), staff consumers first

**Goal:** a pure, deterministic availability computation with a fixed query budget, attacked by an adversarial suite. Then its first three consumers, all on the staff side: nearby free slots when a booking hits `Conflict`, buffer tails on the calendar, and the out-of-hours "book anyway?" confirmation.

### 4.1 Branch: `step/4-availability-engine`

### 4.2 `Availability`

`app/models/availability.rb`:

```ruby
# Bookable start times for one practitioner + service at a location —
# computed per request, never stored (plan §6), and ADVISORY: the
# exclusion constraint decides who actually gets a slot.
#
#   working windows        (WorkingHours: rules + exceptions; breaks are gaps)
#   minus blocking reservations (booked, or held and not yet expired — their
#                          spans already include the existing appointments' buffers)
#   chunked at the slot granularity, counted from each window's start,
#   keeping starts whose SERVICE time fits inside the window and whose
#   service + buffer overlaps no blocking reservation (the buffer may run
#   past the window's end — guide decision),
#   within lead time and horizon when booking rules apply (public callers).
#
# Query budget is FIXED per call (resource, override, tenant defaults, rules,
# exceptions, reservations) — never one query per day or per slot. Public
# callers are anonymous (Step 5), so the cost is an abuse surface.
class Availability
  Slot = Data.define(:starts_at, :ends_at)   # service time; the reservation adds the buffer

  def initialize(practitioner:, service:, location:, now: Time.current,
                 duration_minutes: nil, buffer_minutes: nil, except_appointment_id: nil)
    @practitioner, @service, @location, @now = practitioner, service, location, now
    @duration_minutes = duration_minutes   # reschedules pass the appointment's snapshot
    @buffer_minutes = buffer_minutes
    @except_appointment_id = except_appointment_id   # a reschedule never blocks itself
  end

  # from/to: local civil Dates, inclusive.
  def slots(from:, to:, apply_booking_rules: true)
    return [] unless resource
    dates = apply_booking_rules ? clamp_to_horizon(from..to) : (from..to)
    windows = WorkingHours.windows(resource:, location: @location, dates:).values.flatten.sort_by(&:begin)
    return [] if windows.empty?

    blocking = blocking_reservations(windows.first.begin, windows.last.end + buffer)
    earliest = apply_booking_rules ? @now + @service.effective_min_lead_time_minutes.minutes : @now

    windows.flat_map do |window|
      starts = []
      t = window.begin
      while t + duration <= window.end
        span_end = t + duration + buffer
        if t >= earliest && blocking.none? { |r| r.starts_at < span_end && r.ends_at > t }
          starts << Slot.new(starts_at: t, ends_at: t + duration)
        end
        t += granularity
      end
      starts
    end
  end

  # The server-side re-check every public booking runs (decision 4).
  def available?(starts_at)
    date = starts_at.in_time_zone(@location.tz).to_date
    slots(from: date, to: date).any? { |slot| slot.starts_at == starts_at }
  end

  # For the staff out-of-hours warning: does the SERVICE time sit inside a
  # working window? Ignores reservations and booking rules.
  def within_working_hours?(starts_at)
    return false unless resource
    date = starts_at.in_time_zone(@location.tz).to_date
    WorkingHours.windows(resource:, location: @location, dates: [ date ])
                .fetch(date).any? { |w| w.begin <= starts_at && starts_at + duration <= w.end }
  end

  # Staff suggestions after a Conflict: free starts on the same local day,
  # closest first, ignoring lead time and horizon (staff may book anytime),
  # never in the past.
  def nearby(around:, limit: 6)
    date = around.in_time_zone(@location.tz).to_date
    slots(from: date, to: date, apply_booking_rules: false)
      .min_by(limit) { |slot| (slot.starts_at - around).abs }
      .sort_by(&:starts_at)
  end

  private

  def resource
    # Same predicate as Appointment.book! — anything this offers, book! accepts.
    @resource ||= Resource.active.practitioner.joins(:user).merge(User.active).find_by(user: @practitioner)
  end

  # Memoized: duration_minutes_for is a query, and the budget is fixed.
  def duration    = @duration ||= (@duration_minutes || @service.duration_minutes_for(@practitioner)).minutes
  def buffer      = @buffer ||= (@buffer_minutes || @service.buffer_minutes).minutes
  def granularity = @granularity ||= @service.effective_slot_granularity_minutes.minutes

  def clamp_to_horizon(dates)
    last = @now.in_time_zone(@location.tz).to_date + @service.effective_booking_horizon_days
    dates.begin..[ dates.end, last ].min
  end

  def blocking_reservations(from, to)
    scope = resource.reservations
                    .where("starts_at < ? AND ends_at > ?", to, from)
                    .where("status = 'booked' OR (status = 'held' AND expires_at > ?)", @now)
    scope = scope.where.not(appointment_id: @except_appointment_id) if @except_appointment_id
    scope.select(:starts_at, :ends_at).to_a   # reservations only — never appointments or patients
  end
end
```

If `clamp_to_horizon` leaves an empty range (`from` is already past the horizon), `WorkingHours.windows` gets no dates and the result is `[]`. Spec it.

### 4.3 Staff consumer 1 — nearby slots when a booking conflicts

`Staff::AppointmentsController`:

- `create`, `rescue Appointment::Conflict`: compute `@suggestions = Availability.new(practitioner: @practitioner, service: @service, location: @location).nearby(around: starts_at)` and render them under the conflict message as links to `new_appointment_path(practitioner_id:, service_id:, starts_at: <local "YYYY-MM-DDTHH:MM">, patient_id:)`. Teach `new` to prefill `service_id` and the chosen `patient_id` the same way it already prefills `practitioner_id` and `starts_at`.
- `update` (reschedule), `rescue Appointment::Conflict`: build the engine with the appointment's own snapshot duration (`(@appointment.ends_at - @appointment.starts_at) / 60`), its buffer (reservation end − appointment end), and `except_appointment_id: @appointment.id`. Render the suggestions as links to `edit_appointment_path(@appointment, starts_at: …)`; teach `edit` to prefill from `params[:starts_at]` when present.
- No suggestions available → "No other free times that day."

### 4.4 Staff consumer 2 — buffer tails on the calendar

In `app/views/staff/calendar/_day.html.erb`, after each appointment block, when `reservation.ends_at > appointment.ends_at`, render a `div.buffer-tail` (`aria-hidden="true"`) positioned on the rows from the appointment's local end for `((reservation.ends_at - appointment.ends_at) / 60).round` minutes, using the existing `calendar_row` / `calendar_row_span` helpers. Style it in `calendar.css` as a light hatch. This closes the Phase 1 entry TODO. The constraint already enforced buffers; now staff can see why a slot is "busy".

### 4.5 Staff consumer 3 — "outside working hours — book anyway?" (decisions 4 and 10)

In `create` and `update`, after parsing the time and before `book!` / `reschedule!`:

```ruby
unless params[:confirm_outside_hours] == "1" || availability.within_working_hours?(starts_at)
  return render_booking_form(:new, outside_hours: true)   # 422, everything else intact
end
```

The re-rendered form shows "That time is outside <practitioner name>'s working hours. Book anyway?" with a checkbox named `confirm_outside_hours` (value `1`) and the submit button. Any staff role may confirm (decision 10). When it was confirmed, the audit event (`appointment.created` / `appointment.rescheduled`) adds `outside_working_hours: true` to its metadata. A practitioner with no working hours at all counts as "outside", so every booking for them asks; that's correct, and the message nudges the admin to set hours.

### Specs to write

- `spec/models/availability_spec.rb`, the adversarial suite. Pin time with `travel_to`, use UTC literals for reservations, and plant reservations through `create_reservation!`:
  - basic chunking: a 09:00–12:00 window, 60-min service, 15-min granularity → starts 09:00…11:00 (last start ends exactly at 12:00);
  - **service-time fit:** a slot whose service would cross the window end is excluded; a slot whose *buffer* crosses the window end is included;
  - **buffer collisions:** an existing booking 10:00–11:00 with its 15-min buffer (reservation to 11:15) blocks 11:00 and allows 11:15; a candidate whose own buffer would overlap the next reservation is excluded;
  - **break as gap:** no slot starts inside the gap, and no service time straddles it;
  - **DST:** spring-forward and fall-back days produce slots at the right local times (assert local labels, e.g. `09:00` on 2026-03-08 and 2026-11-01 in Toronto); a 14-day span across a transition keeps every slot on the wall clock;
  - **lead time crossing midnight:** `now` 22:30 Monday with a 12-hour lead → Tuesday 10:30 is the first slot;
  - **horizon:** last allowed date included, next excluded; `apply_booking_rules: false` ignores both but never returns past times;
  - **reservation states:** held + unexpired blocks; held + expired doesn't; cancelled doesn't; booked does;
  - **who:** a deactivated practitioner → `[]`; removed from booking → `[]`; a practitioner override (duration 45) changes the chunk length;
  - **granularity alignment:** a block starting 09:10 with 15-min granularity yields 09:10, 09:25, …;
  - `available?` is true only for an exact slot start; a time 5 minutes off is false;
  - `except_appointment_id` lets a reschedule suggestion overlap the appointment's own current reservation;
  - `within_working_hours?` true inside, false across a block edge or on a day off.
- `spec/models/availability_query_budget_spec.rb`: count `sql.active_record` notifications (skip `SCHEMA`, `TRANSACTION` and nil names) for a 1-day and a 14-day call. They must be **equal**, and no captured SQL may mention `patients` or `appointments`.
- `spec/isolation/availability_isolation_spec.rb`: tenant B's reservation at the same instant on B's own resource never removes a slot from A's result:
  - both layers set;
  - RLS only: `with_rls_tenant(a) { ActsAsTenant.without_tenant { … } }` still shows A's slots unaffected;
  - ORM layer only, with no RLS setting: the engine finds no rules and returns `[]`, failing closed rather than computing from nothing visible;
  - passing tenant B's practitioner under A's context returns `[]`.
- Request specs (`spec/requests/staff_appointments_spec.rb`): a conflicting create re-renders 422 with suggestion links whose `starts_at` are free and local; a conflicting reschedule suggests times that ignore its own reservation; an out-of-hours create without confirmation → 422 with the warning and **no** appointment row; with `confirm_outside_hours=1` → created, audit metadata has `outside_working_hours: true`; reception can confirm too (decision 10).
- `spec/requests/staff_calendar_spec.rb`: an appointment with a buffered service renders a `.buffer-tail` spanning the buffer's rows; one without a buffer renders none.

### Gotchas

- **Never validate overlap in Ruby before booking.** The engine suggests; `book!` and the constraint decide. A suggestion that's taken by the time staff click it is a normal `Conflict` with fresh suggestions.
- `Availability#available?` compares instants. The public form posts a UTC ISO-8601 string (Step 8), so parse with `Time.iso8601` and compare `==`. Never compare formatted strings.
- `effective_*` reads `service.tenant`. Inside a request the tenant is loaded once; in specs, make sure the factory's service and the location share the tenant.
- Times in specs: UTC literals in, local labels out. Assert both on DST days.

**Done when:** the suite is green including the adversarial, budget and isolation specs; dev walkthrough: book over an existing appointment and click a suggestion to book it; reschedule onto a conflict and use a suggestion; book outside hours (warning, then confirmed); buffer tails visible on the calendar; CI green.

---

## Step 5 — Public site shell: branding and read-only availability

**Goal:** `clinic-a.openvisit.ca` becomes a real, branded public page: logo (Active Storage → DO Spaces, tenant-scoped per decision 12), colours, the online-bookable services, their practitioners, and **browsable availability with no booking yet**. A host-wide rate-limit baseline and a strict CSP land in the same step.

### 5.1 Branch: `step/5-public-site-shell`

### 5.2 Gems

```ruby
gem "aws-sdk-s3", require: false   # Active Storage S3 service (DO Spaces)
gem "rack-attack"                  # throttles for the anonymous surface
```

### 5.3 Active Storage, tenant-scoped (decision 12)

1. `bin/rails active_storage:install`. Edit the generated `CreateActiveStorageTables` migration: `include MigrationHelpers::TenantScoped`, and at the end of `change` add
   ```ruby
   # Tenant-owned like every other table (Phase 2 decision 12): Phase 3's
   # patient attachments will live here.
   add_tenant_scoping :active_storage_blobs
   add_tenant_scoping :active_storage_attachments
   add_tenant_scoping :active_storage_variant_records
   ```
2. `config/application.rb`: `config.active_storage.draw_routes = false`. The engine's generic `/rails/active_storage/...` endpoints don't know about tenants; files are served only by our controllers.
3. `config/initializers/active_storage_tenancy.rb`:
   ```ruby
   # Active Storage's engine models get both tenant layers (decision 12).
   ActiveSupport.on_load(:active_storage_blob) do
     acts_as_tenant(:tenant)
     # Every blob is created by TenantFile.upload!, already identified and
     # marked analyzed, so Active Storage never enqueues ActiveStorage::
     # AnalyzeJob — a job that would load the blob with no tenant set and die
     # on fail-closed RLS. This guard makes the rule executable.
     before_create { raise TenantFile::UnsanctionedUpload unless analyzed }
   end
   ActiveSupport.on_load(:active_storage_attachment) { acts_as_tenant(:tenant) }
   ActiveSupport.on_load(:active_storage_variant_record) { acts_as_tenant(:tenant) }
   ```
4. `app/models/tenant_file.rb`, the one sanctioned upload path:
   ```ruby
   # The one way a file enters Active Storage (Phase 2 Step 5). The type is
   # identified from the file's BYTES (Marcel, content only: no filename, no
   # browser-declared type), so an SVG or HTML file renamed logo.png is refused.
   module TenantFile
     class UnsanctionedUpload < StandardError; end
     class Rejected < StandardError; end

     RASTER_IMAGES = %w[image/png image/jpeg image/webp].freeze

     def self.upload!(uploaded, allowed_types:, max_bytes:)
       raise Rejected, "Choose a file." if uploaded.blank?
       raise Rejected, "That file is too large (maximum #{max_bytes / 1.megabyte} MB)." if uploaded.size > max_bytes
       io = uploaded.tempfile
       type = Marcel::MimeType.for(io)
       raise Rejected, "Upload a PNG, JPEG or WebP image." unless allowed_types.include?(type)
       io.rewind
       ActiveStorage::Blob.create_and_upload!(
         io:, filename: uploaded.original_filename, content_type: type,
         identify: false, metadata: { analyzed: true }
       )
     end
   end
   ```
5. `app/jobs/purge_unattached_blob_job.rb`: replaced or removed files are purged by a tenant-scoped job, never by Active Storage's own `purge_later`, whose job would run without a tenant:
   ```ruby
   class PurgeUnattachedBlobJob < ApplicationJob
     include TenantScopedJob
     self.enqueue_after_transaction_commit = true

     def perform(_tenant_id, blob_id)
       blob = ActiveStorage::Blob.find_by(id: blob_id)
       # Only if nothing references it any more: a rolled-back replacement
       # must not destroy the file still in use.
       blob.purge if blob && blob.attachments.none?
     end
   end
   ```
6. `config/storage.yml`:
   ```yaml
   # DigitalOcean Spaces, TOR1 — S3-compatible, Canadian residency (plan §5).
   # Private bucket: files are only ever served through our controllers.
   spaces:
     service: S3
     endpoint: https://tor1.digitaloceanspaces.com
     region: tor1
     bucket: <%= ENV["SPACES_BUCKET"] %>
     access_key_id: <%= ENV["SPACES_ACCESS_KEY_ID"] %>
     secret_access_key: <%= ENV["SPACES_SECRET_ACCESS_KEY"] %>
     public: false
   ```
   `production.rb`: `config.active_storage.service = :spaces` (staging inherits it). In `deploy.yml`, add `SPACES_BUCKET: openvisit-production` to `env.clear` and `SPACES_ACCESS_KEY_ID` / `SPACES_SECRET_ACCESS_KEY` to `env.secret`; in `deploy.staging.yml`, `SPACES_BUCKET: openvisit-staging`, with the same two secret names (remember: the staging list replaces production's). Wire the values through `.kamal/secrets` and `.kamal/secrets.staging` from the developer's environment.
7. Gotcha to check on staging first: recent `aws-sdk-s3` versions send CRC32 checksums by default, which some S3-compatible services reject. If uploads fail with checksum or `InvalidArgument` errors, add `request_checksum_calculation: "when_required"` and `response_checksum_validation: "when_required"` to the `spaces` service. If signing fails, try `region: us-east-1`. Staging exists precisely so this fails there.

### 5.4 Branding, names, and addresses

Migrations (no new tables):

```ruby
add_column :tenants, :brand_primary_color, :string
add_column :tenants, :brand_accent_color,  :string
add_check_constraint :tenants, "brand_primary_color ~ '^#[0-9a-f]{6}$'", name: "tenant_brand_primary_hex"
add_check_constraint :tenants, "brand_accent_color ~ '^#[0-9a-f]{6}$'",  name: "tenant_brand_accent_hex"

add_column :locations, :address, :text     # the clinic's street address: public, not PHI

add_column :users, :display_name, :string  # staff identity shown to patients: not PHI
# users has no RLS, so the owner's backfill reaches every tenant's rows.
execute "UPDATE users SET display_name = split_part(email_address, '@', 1) WHERE display_name IS NULL"
```

Models:

- `Tenant`: `normalizes :brand_primary_color, :brand_accent_color, with: ->(c) { c.strip.downcase.presence }`; `validates ... format: { with: /\A#[0-9a-f]{6}\z/ }, allow_nil: true` (the constraint is the backstop; the validation is the form message). Add `has_one_attached :logo, dependent: false` and a comment: `dependent: false` because Active Storage's default `purge_later` job runs without a tenant; replacements go through `PurgeUnattachedBlobJob`.
- `User`: `validates :display_name, presence: true, length: { maximum: 80 }`. The invite form gains a name field; `Staff::UsersController` gains `edit`/`update` (admin-only) for `display_name` only, and the users route becomes `only: %i[ index new create edit update ]`. Role changes stay out of scope. `TenantBootstrap` takes an optional display name, defaulting to the email's local part.
- Staff screens switch from `email_address` to `display_name` wherever a practitioner is named: calendar heading and roster links, booking-form select, appointment page.
- The location form gains the address field.

**`Staff::BrandingsController`** (admin, `resource :branding, only: %i[ edit update ]`). Colours use `<input type="color">` (it submits lowercase `#rrggbb`). The logo is a file field plus a "Remove logo" checkbox. In `update`, inside the existing `with_tenant_transaction`:

```ruby
@current_tenant.assign_attributes(branding_params)   # colours
# Every check runs BEFORE any side effect. The request transaction commits
# even when this action re-renders 422, so a failure after detach or upload
# would keep a removed logo or orphan an uploaded file.
@current_tenant.validate!                            # colours: RecordInvalid → 422, nothing changed
removing = params[:remove_logo] == "1"
# upload! checks type and size before it creates or uploads anything.
new_blob = TenantFile.upload!(params[:logo], allowed_types: TenantFile::RASTER_IMAGES,
                              max_bytes: 1.megabyte) if params[:logo].present? && !removing
old_blob = @current_tenant.logo.blob if @current_tenant.logo.attached?
if removing
  @current_tenant.logo.detach                        # deletes the attachment row immediately, keeps the blob
elsif new_blob
  @current_tenant.logo.attach(new_blob)
end
@current_tenant.save!
PurgeUnattachedBlobJob.perform_later(@current_tenant.id, old_blob.id) if old_blob && old_blob != @current_tenant.logo.blob
```

Rescue `TenantFile::Rejected` and `ActiveRecord::RecordInvalid` and re-render 422 with the message. Branding isn't patient data: no audit. *(Review fix, 2026-10-07: the first draft validated the colours last, so "Remove logo" plus an invalid colour returned 422 but still removed the logo.)*

### 5.5 The public surface's structure

**Routes.** Add this block **above** the global `root "home#index"`:

```ruby
# Public clinic surface (Phase 2 Step 5): tenant subdomains only — never
# the staff app. (app.) and never the apex. Same first-label rule as the
# staff constraint.
constraints ->(req) { (sub = req.subdomains.first).present? && sub != "app" } do
  scope module: :public, as: :public do
    root "booking_pages#show"
    get "logo" => "logos#show", as: :logo
    get "brand-styles" => "brand_styles#show", as: :brand_styles
    resources :services, only: :show do
      resources :practitioners, only: :show   # the availability week view
    end
  end
end
```

`HomeController` keeps serving the apex only.

**`allow_browser` moves from `ApplicationController` to `Staff::BaseController`.** The public pages are plain, JavaScript-free HTML, and a patient on an older phone must not get "Your browser is not supported" from a clinic's booking page.

**`app/controllers/public/base_controller.rb`:**

```ruby
module Public
  # Base for every anonymous clinic page (Phase 2 Steps 5 and 8). Tenant from
  # the subdomain (TenantResolvable via PublicController), both layers via
  # PublicController's around_action. No JavaScript, a strict CSP, and every
  # request throttled by rack-attack before it gets here.
  class BaseController < PublicController
    layout "public"
    before_action :require_clinic

    content_security_policy do |policy|
      policy.default_src :none
      policy.img_src     :self
      policy.style_src   :self
      policy.font_src    :self
      policy.form_action :self
      policy.base_uri    :none
      policy.frame_ancestors :none
    end

    private

    def require_clinic
      head :not_found unless @current_tenant
    end

    def clinic_location
      @clinic_location ||= Location.order(:id).first   # single-location UI (guide decision)
    end
    helper_method :clinic_location
  end
end
```

**`app/views/layouts/public.html.erb`:** no `javascript_importmap_tags`. It links `stylesheet_link_tag "public"` (a new `app/assets/stylesheets/public.css`) and then `<link rel="stylesheet" href="<%= public_brand_styles_path %>">`. The header shows the logo (`<img src="<%= public_logo_path %>" alt="<%= @current_tenant.name %>">`, only when attached), the clinic name, and the location's name and address. Flash messages render with classes, never `style=` attributes (the CSP forbids inline styles).

**Controllers** (all under `Public::`):

| Controller | Behavior |
|---|---|
| `BookingPagesController#show` | Lists `Service.active.where(online_bookable: true).order(:name)`: name, default duration, default price (`format_cents`), and the note "length and price can vary by practitioner". No location → "Online booking isn't available yet." |
| `ServicesController#show` | `@service = Service.active.where(online_bookable: true).find(params[:id])` (anything else 404s). Practitioners: `User.bookable.where(resources: { id: ShiftRule.where(location: clinic_location).effective_between(today, today + horizon).select(:resource_id) }).order(:display_name)`, each with `duration_minutes_for` / `price_cents_for`, linking to the availability page. |
| `PractitionersController#show` | `@practitioner = User.bookable.find(params[:id])` (404 otherwise). `?week=YYYY-MM-DD` (default: this local week; `Date::Error` → redirect without the param). Renders seven Monday-first columns of `Availability#slots` start times as **plain text**, with a banner "Online booking opens soon". Step 8 turns each time into a link. Previous/next week links are bounded by today and the horizon. |
| `LogosController#show` | `raise ActiveRecord::RecordNotFound unless @current_tenant.logo.attached?`; `blob = @current_tenant.logo.blob`; `expires_in 5.minutes, public: true`; `send_data blob.download, type: blob.content_type, disposition: "inline", filename: blob.filename.to_s`. Use **`send_data`, not `ActiveStorage::Streaming`**: that module includes `ActionController::Live`, which runs the action on another thread, away from our tenant transaction. Logos are ≤ 1 MB. |
| `BrandStylesController#show` | `render plain: css, content_type: "text/css"` where `css` is `:root { --brand-primary: <hex>; --brand-accent: <hex>; }`, falling back to defaults when nil. The values passed the hex validation and constraint, which is what makes interpolating them safe. `expires_in 5.minutes, public: true`. |

None of these read patient data, so none of them call `Audit.record`. The availability page reads **reservations only** through the engine, never appointments or patients, and a spec proves it.

### 5.6 Rate limiting — `config/initializers/rack_attack.rb`

```ruby
# Throttles for the anonymous surface (Phase 2 guide decision). rack-attack
# runs in middleware: a throttled request costs one cache increment — no
# routing, no session, no tenant transaction. Store: Rails.cache (Solid
# Cache in deployed environments, shared by every process).
class Rack::Attack
  # Every host except the staff app is anonymous. Throttling by HOST makes
  # "every anonymous endpoint is throttled from the commit that creates it"
  # true by construction: a new public route is covered before anyone
  # remembers to cover it.
  def self.public_host?(req) = req.host.to_s.split(".").first != "app"

  throttle("public/ip", limit: 300, period: 5.minutes) do |req|
    req.ip if public_host?(req) && req.path != "/up"
  end

  # Each availability request runs a computation — a scraper looping it is
  # a cheap denial of service.
  throttle("public/availability/ip", limit: 60, period: 1.minute) do |req|
    req.ip if public_host?(req) && req.path.match?(%r{\A/services/\d+/practitioners/\d+\z})
  end

  self.throttled_responder = lambda do |request|
    period = (request.env["rack.attack.match_data"] || {})[:period] || 60
    [ 429, { "content-type" => "text/plain", "retry-after" => period.to_s },
      [ "Too many requests. Please wait a few minutes and try again.\n" ] ]
  end
end
```

`req.ip` is the real client IP behind kamal-proxy and Thruster (verified in Step 2 §2.10). rack-attack inserts its middleware automatically; confirm with `bin/rails middleware | grep Rack::Attack`.

Test support, in `spec/support/rack_attack.rb`. The test environment's cache is `:null_store`, which never counts:

```ruby
RSpec.configure do |config|
  config.before(:each, type: ->(t) { %i[request system].include?(t) }) do
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    Rack::Attack.reset!
  end
end
```

(If the lambda form of the metadata filter isn't supported by the installed RSpec, use two `before(:each, type: :request)` / `type: :system` hooks.)

**Caching rule, recorded for later steps:** nothing on the public surface is fragment- or page-cached in Phase 2. If caching is ever added, every cache key includes the tenant id.

### 5.7 Seeds

Development only: brand colours for both tenants (visibly different), `online_bookable: true` on "Initial Consultation" and "Follow-up Visit" (not "Extended Treatment", so the toggle is visible), display names for the four personas, and a street address for each location.

### Specs to write

- Isolation: `spec/isolation/active_storage_isolation_spec.rb`, applying the shared example to all three tables. Build rows under `as_tenant` with `TenantFile.upload!` on a fixture PNG (`spec/fixtures/files/logo.png`); for variant records, create one directly with a stub blob. The meta-spec now lists the three tables automatically.
- `spec/models/tenant_file_spec.rb`: a PNG is accepted; an SVG renamed `logo.png` is rejected; a text file is rejected; a file over the limit is rejected; the browser-declared content type is ignored.
- `spec/models/active_storage_guard_spec.rb`: `ActiveStorage::Blob.create_and_upload!` without `analyzed` metadata raises `UnsanctionedUpload`, and so does `tenant.logo.attach(io:, filename:)`.
- `spec/requests/staff_branding_spec.rb`:
  - admin uploads a logo and it's attached;
  - replacing enqueues `PurgeUnattachedBlobJob` with the old blob id;
  - the job purges an unattached blob and leaves an attached one;
  - an invalid colour → 422;
  - "Remove logo" with an invalid colour → 422, and the logo is **still attached**;
  - a new file with an invalid colour → 422, and no `active_storage_blobs` row was created;
  - a rejected file → 422 with the message;
  - practitioner/reception are redirected;
  - clinic B's tenant row is unchanged.
- `spec/requests/public_booking_page_spec.rb`:
  - the booking page lists only this tenant's active, online-bookable services (not B's, not offline ones, not retired ones);
  - non-online, retired or foreign service ids → 404;
  - non-bookable or foreign practitioner ids → 404;
  - availability renders the engine's slots with local labels;
  - weeks past the horizon render no slots and no "next" link;
  - a garbage `week` → redirect;
  - an old-browser User-Agent still gets 200.
- `spec/requests/public_assets_spec.rb`:
  - `/logo` returns the image bytes with the right content type and `x-content-type-options: nosniff`, and 404s with no logo;
  - each clinic host serves only its own logo;
  - `/brand-styles` returns CSS with that tenant's colours;
  - public paths on `app.` and on the apex → 404.
- `spec/requests/public_csp_spec.rb`: public responses carry a CSP with `default-src 'none'` and `frame-ancestors 'none'`; the rendered HTML of every public page contains no `<script` and no ` style=`; staff responses are unaffected.
- `spec/requests/rack_attack_spec.rb`:
  - the 301st public request from one IP within 5 minutes → 429 with `retry-after`;
  - a different `REMOTE_ADDR` is unaffected;
  - `app.` requests are never counted by the public throttle;
  - the 61st availability request within a minute → 429;
  - `/up` is never throttled.
- `spec/isolation/request_isolation_spec.rb`: extend it so clinic A's booking page never shows clinic B's service names, and an availability request issues no SQL touching `patients` or `appointments`.

### Gotchas

- **Never call `attach(params[:file])`.** The guard raises, on purpose. Uploads go through `TenantFile.upload!`.
- **Never use `has_one_attached`'s default `dependent: :purge_later`.** Its job runs without a tenant and fails closed, silently leaving orphaned files in the bucket.
- With `draw_routes = false`, `url_for(blob)` and `rails_blob_path` raise. That's intended; every file has its own tenant-aware route.
- The CSP forbids inline styles and scripts on public pages. Don't reach for `'unsafe-inline'`; put styles in `public.css`.
- `Rails.cache` is `:null_store` in test. Any spec that expects a 429 needs the memory store from `spec/support/rack_attack.rb`.
- The service and practitioner ids in public URLs are sequential and so enumerable. That's harmless: every lookup is tenant-scoped and online-bookable-filtered, and the baseline throttle caps enumeration speed.

**Done when:**
- The suite is green, and the isolation meta-spec now includes the three Active Storage tables.
- **Dev walkthrough:** upload a logo and pick colours as clinic-a's admin; browse `clinic-a.lvh.me:3000` from services to practitioner to a week of availability whose times match the working hours minus bookings; `clinic-b.lvh.me:3000` shows different branding and services.
- **Staging:** the logo uploads to the `openvisit-staging` Spaces bucket and renders on `clinic-a.staging.openvisit.ca`.
- `curl -sI https://clinic-a.staging.openvisit.ca/` shows the CSP header.
- A throttle drill on staging (`for i in $(seq 70); do curl -s -o /dev/null -w "%{http_code}\n" https://clinic-a.staging.openvisit.ca/services/<id>/practitioners/<id>; done | sort | uniq -c`) shows 429s after 60.
- CI is green.

---

## Step 6 — Email infrastructure (SES)

**Goal:** ActionMailer delivers through SES `ca-central-1` via one tenant-safe job; every message carries its tenant as an SES tag; an SNS webhook verifies signatures and records bounces and complaints as digest-keyed suppressions without ever searching across tenants; bounced addresses are surfaced to staff. The first senders are the staff flows: invitations are now emailed, and password resets get a real delivery path.

### 6.1 Branch: `step/6-email-ses`

### 6.2 Account side (developer)

- The SES domain identity from Step 1 shows "Verified", and DKIM/SPF/DMARC records pass. Note whether production access has been granted. Until it has, deployed environments only reach verified addresses and the SES mailbox simulator.
- Create two **configuration sets**, `openvisit-production` and `openvisit-staging`. Give each an **SNS event destination** publishing *Bounce*, *Complaint* and *Reject* events to its own topic (`openvisit-ses-events-production` / `-staging`, region `ca-central-1`).
- Leave SES's **account-level suppression list** on for bounces and complaints. It's a second net under ours.
- Create **SMTP credentials** (one IAM user per environment) and store them in the password manager.
- After this step deploys, add an HTTPS subscription on each topic pointing at `https://app.openvisit.ca/webhooks/ses` (staging: `https://app.staging.openvisit.ca/webhooks/ses`). The webhook confirms the subscription itself.

### 6.3 Delivery configuration

`config/environments/production.rb` (staging inherits it):

```ruby
config.action_mailer.delivery_method = :smtp
config.action_mailer.smtp_settings = {
  address: "email-smtp.ca-central-1.amazonaws.com", port: 587,
  user_name: ENV["SES_SMTP_USERNAME"], password: ENV["SES_SMTP_PASSWORD"],
  authentication: :login, enable_starttls: true
}
# Failures must raise so the job retries and Sentry sees them.
config.action_mailer.raise_delivery_errors = true
```

Deploy wiring: `SES_SMTP_USERNAME` / `SES_SMTP_PASSWORD` go in `env.secret` (both destination files plus the secrets files); `SES_CONFIGURATION_SET` and `SES_SNS_TOPIC_ARN` go in `env.clear` with per-environment values.

`config/environments/development.rb`: `config.action_mailer.delivery_method = :file` and `config.action_mailer.file_settings = { location: Rails.root.join("tmp/mails") }`, so walkthroughs can open the messages. `staging.rb` registers `StagingSubjectInterceptor`, which prefixes every subject with `[Staging] `.

### 6.4 `ApplicationMailer` — every message names its tenant

```ruby
class ApplicationMailer < ActionMailer::Base
  default from: email_address_with_name("no-reply@openvisit.ca", "openvisit")
  layout "mailer"
  after_action :tag_for_ses

  # The ONLY way to send (Phase 2 obligation): PatientMailer.deliver_later_for(:x, record)
  def self.deliver_later_for(action, record)
    TenantMailDeliveryJob.perform_later(record.tenant_id, name, action.to_s, record.class.name, record.id)
  end

  private

  # SES returns message tags in bounce/complaint notifications. This tag is
  # how the pre-tenant webhook learns which clinic a bounce belongs to
  # without searching every tenant (Phase 2 Step 6). A mailer action that
  # doesn't set @tenant fails loudly here.
  def tag_for_ses
    raise ArgumentError, "#{self.class.name}##{action_name} must set @tenant" unless @tenant
    headers["X-SES-MESSAGE-TAGS"] = "tenant=#{@tenant.id}, mail=#{self.class.name.underscore}-#{action_name}"
    headers["X-SES-CONFIGURATION-SET"] = ENV["SES_CONFIGURATION_SET"] if ENV["SES_CONFIGURATION_SET"].present?
  end
end
```

SES tag values allow only letters, digits, `_` and `-`. Keep mailer class names namespace-free so `underscore` never produces a `/`.

### 6.5 `TenantMailDeliveryJob`

```ruby
# Every email leaves through here (Phase 2 obligation). ActionMailer's own
# deliver_later job would locate record arguments through GlobalID's
# UnscopedLocator before any tenant is set (guide decision: ids, never
# records). This job enters the tenant at both layers, THEN loads.
class TenantMailDeliveryJob < ApplicationJob
  include TenantScopedJob
  # The record is usually created in the same request transaction; enqueueing
  # before COMMIT could run the job before the row is visible.
  self.enqueue_after_transaction_commit = true
  retry_on Net::OpenTimeout, Net::ReadTimeout, Net::SMTPServerBusy, Errno::ECONNRESET,
           wait: :polynomially_longer, attempts: 5

  def perform(_tenant_id, mailer_name, action, record_class, record_id)
    mailer = mailer_name.constantize
    raise ArgumentError, "#{mailer_name} is not an ApplicationMailer" unless mailer < ApplicationMailer
    record = record_class.constantize.find(record_id)
    mailer.public_send(action, record).deliver_now
  end
end
```

### 6.6 The ids-only rule enforces itself: two guards

Until now, "ids, never records" has been a convention backed by a grep. Two small guards make breaking it fail loudly in dev and in the specs, the same way `Reservation.derive` and Step 5's Active Storage guard turn conventions into errors. (Developer-approved addition, 2026-10-06.)

**Guard 1 — `TenantScopedJob` refuses record arguments.** In `app/jobs/concerns/tenant_scoped_job.rb`, add the check and call it in two places. At enqueue, the error points at the line that queued the job. At the top of `around_perform`, it catches the one path that skips enqueue callbacks: `ActiveJob.perform_all_later` pushes jobs onto the queue **without running enqueue callbacks** (verified in activejob 8.1.4). The rest of the `around_perform` body is unchanged.

```ruby
module TenantScopedJob
  extend ActiveSupport::Concern

  included do
    # Ids, never records (Phase 2 guide decision). A record argument is
    # located by GlobalID's UnscopedLocator BEFORE around_perform sets the
    # tenant: the acts_as_tenant layer is off, and for users (no RLS)
    # nothing checks the tenant at all. Refused at enqueue (the error points
    # at the caller) and again at perform (perform_all_later skips enqueue
    # callbacks).
    before_enqueue { |job| TenantScopedJob.refuse_records!(job) }

    around_perform do |job, block|
      TenantScopedJob.refuse_records!(job)
      tenant = Tenant.find(job.arguments.first)
      # … unchanged: transaction + set_config + ActsAsTenant.with_tenant …
    end
  end

  def self.refuse_records!(job)
    return unless record_argument?(job.arguments)
    raise ArgumentError, "#{job.class.name}: pass ids, not records — tenant-scoped jobs load their records inside perform"
  end

  # Anything GlobalID would serialize, at any depth.
  def self.record_argument?(value)
    case value
    when GlobalID::Identification then true
    when Array then value.any? { |item| record_argument?(item) }
    when Hash  then value.any? { |key, item| record_argument?(key) || record_argument?(item) }
    else false
    end
  end
end
```

**Guard 2 — plain `deliver_later` raises.** `app/jobs/refused_mail_delivery_job.rb`:

```ruby
# Plain deliver_later is banned (Phase 2 Step 6): ActionMailer's own job
# would locate record arguments with no tenant set. ApplicationMailer points
# delivery_job here, so a stray deliver_later fails loudly in dev and in the
# specs instead of quietly working by accident (as the password reset did).
# Not an ApplicationJob, so the Step 7 job meta-spec doesn't apply to it.
class RefusedMailDeliveryJob < ActionMailer::MailDeliveryJob
  before_enqueue do |job|
    raise ArgumentError, "Use #{job.arguments.first}.deliver_later_for(:action, record) instead of deliver_later"
  end
end
```

In `ApplicationMailer`, add `self.delivery_job = RefusedMailDeliveryJob`. `deliver_now` stays available: `TenantMailDeliveryJob` calls it inside its tenant context, and Step 9's sweep checks that nothing else does.

**Ordering:** guard 2 lands in the same commit as switching `Staff::PasswordsController#create` to `deliver_later_for` (§6.9). Until that switch, the password reset is the one plain `deliver_later` in the app, and guard 2 would break it.

### 6.7 Suppression

**Key.** In `KeySource`:

```ruby
# Keyed digest of an email address (Phase 2 Step 6): the platform-level
# suppression list and the per-email booking throttle store this, never the
# address. Derived from the Active Record encryption primary key, so no new
# secret to manage, and it moves with the key source when KMS lands.
def self.email_digest(address)
  @email_digest_key ||= ActiveSupport::KeyGenerator
    .new(Array(active_record_encryption.primary_key).first, hash_digest_class: OpenSSL::Digest::SHA256)
    .generate_key("openvisit/email-digest/v1", 32)
  OpenSSL::HMAC.hexdigest("SHA256", @email_digest_key, address.to_s.strip.downcase)
end
```

**Table.** `email_suppressions` is **platform-level, with no `tenant_id`**:

```ruby
# Platform-level on purpose — NOT tenant-owned (Phase 2 Step 6): a hard
# bounce means the mailbox doesn't exist whichever clinic sent to it, and
# SES judges the whole account. Keyed by an HMAC digest: the table never
# holds an address and never ties one to a clinic.
create_table :email_suppressions do |t|
  t.string :address_digest, null: false, index: { unique: true }
  t.string :reason, null: false   # bounce | complaint
  t.timestamps
end
add_check_constraint :email_suppressions, "reason IN ('bounce','complaint')", name: "email_suppression_reason_valid"
```

Model `EmailSuppression`: `self.suppressed?(address) = exists?(address_digest: KeySource.email_digest(address))`, plus `self.record!(address, reason)`, an upsert on the digest that keeps the first reason.

**Interceptor** (`config/initializers/mail_interceptors.rb`):

```ruby
# Central: no mailer can forget it. Drops any message with a suppressed
# recipient; logs the message id only, never the address.
class SuppressionInterceptor
  def self.delivering_email(message)
    recipients = Array(message.to) + Array(message.cc) + Array(message.bcc)
    return unless recipients.any? { |address| EmailSuppression.suppressed?(address) }
    message.perform_deliveries = false
    Rails.logger.info("[mail] delivery suppressed message_id=#{message.message_id}")
  end
end
ActionMailer::Base.register_interceptor(SuppressionInterceptor)
```

**Staff-visible flags:** `add_column :patients, :email_bounced_at, :timestamptz` and the same on `users`. `Patient` clears it when the email changes (`before_save { self.email_bounced_at = nil if will_save_change_to_email? }`); `User` does the same for `email_address`. The patient page shows "Email to this address bounced on <date>; confirm it with the patient"; the staff list shows "Email bounced".

### 6.8 The SNS webhook

Gemfile: `gem "aws-sdk-sns", require: false` (for `Aws::SNS::MessageVerifier`). Route, inside the existing `app.` constraint block but **outside** `scope module: :staff`: `post "webhooks/ses" => "webhooks/ses#create"`. Throttle it in `rack_attack.rb`: `throttle("webhooks/ses/ip", limit: 300, period: 1.minute) { |req| req.ip if req.path == "/webhooks/ses" }`.

`app/models/tenant_context.rb`, the controller's `with_tenant` shape for non-controller code (webhook processing now; reuse it in future model-layer entry points):

```ruby
module TenantContext
  # Both isolation layers, exactly as ApplicationController#with_tenant and
  # TenantScopedJob set them.
  def self.run(tenant, &block)
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant, &block)
    end
  end
end
```

`app/controllers/webhooks/ses_controller.rb`:

```ruby
require "aws-sdk-sns"

module Webhooks
  # SES bounce/complaint notifications via SNS (Phase 2 Step 6). Pre-tenant,
  # like staff login: the request carries no tenant. The tenant comes from
  # the message's OWN tag (set by ApplicationMailer#tag_for_ses), never from
  # searching patients across tenants — the query this architecture exists
  # to prevent. ActionController::Base: no browser gate, no session, no CSRF
  # (SNS can't send a token; the signature is the authentication).
  class SesController < ActionController::Base
    skip_forgery_protection

    def create
      raw = request.raw_post
      return head :forbidden unless Aws::SNS::MessageVerifier.new.authentic?(raw)
      envelope = JSON.parse(raw)
      return head :forbidden unless envelope["TopicArn"] == ENV["SES_SNS_TOPIC_ARN"]

      case envelope["Type"]
      when "SubscriptionConfirmation" then confirm(envelope["SubscribeURL"])
      when "Notification"             then SesEvent.process(JSON.parse(envelope["Message"]))
      end
      head :ok
    end

    private

    def confirm(url)
      uri = URI(url)
      return unless uri.scheme == "https" && uri.host.end_with?(".amazonaws.com")
      Net::HTTP.get_response(uri)
    end
  end
end
```

`app/models/ses_event.rb`:

```ruby
module SesEvent
  def self.process(event)
    case event["eventType"] || event["notificationType"]
    when "Bounce"
      # Transient bounces (mailbox full, greylisting) are not suppressions.
      return unless event.dig("bounce", "bounceType") == "Permanent"
      addresses = event.dig("bounce", "bouncedRecipients").map { |r| r["emailAddress"] }
      reason = "bounce"
    when "Complaint"
      addresses = event.dig("complaint", "complainedRecipients").map { |r| r["emailAddress"] }
      reason = "complaint"
    else
      return
    end

    addresses.each { |address| EmailSuppression.record!(address, reason) }

    tenant = Tenant.find_by(id: Array(event.dig("mail", "tags", "tenant")).first)
    return unless tenant   # untagged (or a since-deleted tenant): suppression alone

    TenantContext.run(tenant) do
      addresses.each do |address|
        # Deterministic email column: an exact-match lookup INSIDE this tenant only.
        Patient.where(email: address).find_each do |patient|
          next if patient.email_bounced_at
          patient.update!(email_bounced_at: Time.current)
          Audit.record(actor: Audit::SYSTEM, action: "patient.email_bounced", subject: patient, metadata: { reason: })
        end
        User.where(email_address: address.strip.downcase).find_each do |user|
          next if user.email_bounced_at
          user.update!(email_bounced_at: Time.current)
          Audit.record(actor: Audit::SYSTEM, action: "user.email_bounced", subject: user, metadata: { reason: })
        end
      end
    end
  end
end
```

SNS retries deliveries, so processing must be idempotent. The `next if …bounced_at` guards and the upsert make it so.

### 6.9 The first senders: staff mail

- **`StaffMailer#invitation(user)`**: `@tenant = user.tenant`. Subject "You're invited to <clinic name> on openvisit". The body contains the link `edit_invitation_url(token: user.generate_token_for(:invitation), **Hosts.url_options(Hosts.staff))` and its 7-day expiry.
  - `Staff::UsersController#create` now calls `StaffMailer.deliver_later_for(:invitation, @user)` and redirects to the users list with "Invitation emailed to <address>".
  - **The display-once page (`invitation.html.erb`, `show_invitation_link_for`) is deleted.** The admin no longer ever sees an invitation token, which is a small security improvement on top of the Phase 1 promise of "emailed instead of displayed — no rework".
  - `regenerate_invitation` keeps rotating the placeholder password, which revokes old links, and then emails a fresh one ("Resend invitation").
  - **The token is now minted when the job runs, not when the admin clicks.** A resend can wait in the queue (backlog, deploy restart, SMTP retry) while the invitee accepts the first email. A token minted after that, from the new password salt, would be a working password-set link for a live account, which is exactly what Phase 1's `invitation_pending?` gate on regeneration exists to prevent. Two guards:
    - `StaffMailer#invitation` sets `@tenant`, then returns without calling `mail` unless `user.active? && user.invitation_pending?`. A mailer action that never calls `mail` delivers nothing (verified on actionmailer 8.1.4, with an `after_action` setting headers).
    - `Staff::InvitationsController#set_user_by_token` 404s unless `@user&.active? && @user.invitation_pending?`, not just `active?`.

    *(Review fix, 2026-10-07.)*
- **`PasswordsMailer#reset(user)`**: sets `@tenant = user.tenant`; links via `Hosts.url_options(Hosts.staff)`; `Staff::PasswordsController#create` sends with `PasswordsMailer.deliver_later_for(:reset, user)`. The response text stays identical whether or not the account exists.
- **`TenantBootstrap`** emails the invitation through `StaffMailer` (the job enqueues after the bootstrap transaction commits) and prints "Invitation emailed to <address>" instead of the link.

The existing audit events (`user.invited`, etc.) are unchanged. Sending mail is not itself an audit event.

### Specs to write

- `spec/isolation/job_isolation_spec.rb`: extend it with the guard 1 cases. Write them red first: today all of these enqueue or run happily.
  - Define a probe `RecordArgProbeJob` that includes `TenantScopedJob` with `def perform(_tenant_id, *_ignored); end`. It must accept extra arguments: with the existing one-argument probe, a second argument fails with "wrong number of arguments", and the spec would pass for the wrong reason.
  - `perform_later(tenant.id, patient)` raises `ArgumentError` matching `/pass ids, not records/`, and so does the record nested in an array or a hash.
  - `perform_later(tenant.id, patient.id)` enqueues. Include `ActiveJob::TestHelper` so the test adapter is active.
  - The perform-time check: `ActiveJob.perform_all_later(RecordArgProbeJob.new(tenant.id, user))` enqueues (it skips the callbacks), and `perform_enqueued_jobs` then raises the same error. Use a `User` here: the RLS-exempt table is the case nothing else would catch.
- `spec/mailers/refused_mail_delivery_job_spec.rb`: `PasswordsMailer.reset(user).deliver_later` raises `ArgumentError` mentioning `deliver_later_for`; `PasswordsMailer.deliver_later_for(:reset, user)` enqueues `TenantMailDeliveryJob`.
- `spec/jobs/tenant_mail_delivery_job_spec.rb`: performing delivers one message for a record that lives in an RLS'd table (use a `Patient` with a throwaway test mailer defined in the spec); it refuses a non-`ApplicationMailer` class; a job carrying another tenant's id can't find the record (`RecordNotFound`). That last case is isolation in mail form.
- `spec/mailers/application_mailer_spec.rb`: `X-SES-MESSAGE-TAGS` contains `tenant=<id>`; the configuration-set header appears when the env var is set; a mailer action without `@tenant` raises.
- `spec/mailers/staff_mailer_spec.rb` and the updated `spec/mailers/passwords_mailer_spec.rb`: links point at the staff host (first label `app`), parse with `URI` on the default port (no `:{}`), and resolve to the right routes; the invitation token from the email works once. **Late resend:** enqueue a resend, accept the invitation, then perform the queued job → nothing is delivered; and a token minted with `generate_token_for(:invitation)` after acceptance → `GET` and `PATCH` on the invitation 404.
- `spec/models/email_suppression_spec.rb`: the digest is stable across case and whitespace; the table never contains the address (a raw `SELECT` shows only hex); `record!` is idempotent.
- `spec/mailers/suppression_interceptor_spec.rb`: a message to a suppressed address is not delivered (`ActionMailer::Base.deliveries` stays empty); others are.
- `spec/requests/webhooks_ses_spec.rb`. Stub `Aws::SNS::MessageVerifier#authentic?`; real signature verification is exercised on staging.
  - Unauthentic → 403. A wrong `TopicArn` → 403.
  - `SubscriptionConfirmation` fetches the URL (stub `Net::HTTP`); a non-AWS host is never fetched.
  - A permanent bounce tagged for clinic A creates the suppression, flags clinic A's patient with that email, and audits `patient.email_bounced` with actor `System` and no address in the metadata. It does **not** touch clinic B's patient with the same email.
  - A transient bounce does nothing. An untagged bounce records only the suppression. A duplicate delivery is a no-op.
- Request specs: inviting a user enqueues `TenantMailDeliveryJob` and the response contains no token; regenerating an invitation emails a fresh link and revokes the old one; the users list shows "Email bounced" for a flagged user; the patient page shows the bounce banner.
- **Rewrite, don't delete,** the Phase 1 specs in `spec/requests/staff_users_spec.rb` that asserted the displayed invitation link. Each one keeps its intent (one-time, revoked on regeneration, refused for accepted or deactivated accounts), now asserted on the emailed link: read it from `ActionMailer::Base.deliveries` after `perform_enqueued_jobs`.

### Gotchas

- **`deliver_later` is banned, and guard 2 enforces it.** Always use `deliver_later_for`. Step 9's grep stays as a backstop.
- **Keep both guard 1 checks.** The enqueue check gives the useful error; the perform check is the only thing that sees jobs pushed with `perform_all_later`.
- **Jobs that wait for the transaction to commit run their enqueue callbacks at COMMIT** (verified in activejob 8.1.4: the deferred enqueue wraps the callbacks). `TenantMailDeliveryJob` and `PurgeUnattachedBlobJob` are such jobs. For them, a guard 1 error surfaces when the request's transaction commits, not on the `perform_later` line. The backtrace still names the job.
- **Don't route around guard 1** by passing `record.to_global_id.to_s` or a record serialized some other way. That's still a record handle resolved without a tenant. Pass the plain id.
- **Never pass the address to a log line or audit metadata**, including in the webhook. Message ids and patient ids are fine.
- **Verify `enqueue_after_transaction_commit` under transactional tests early.** Write the "inviting enqueues the job" spec first. If the job never appears, read the installed ActiveJob's `EnqueueAfterTransactionCommit` and pick the matching test strategy. Don't drop the setting: production needs it.
- SES's sandbox silently refuses unverified recipients (the send errors with `MessageRejected`). On staging, use verified addresses or the mailbox simulator.
- A complaint is a suppression too. Even transactional mail stops for an address that marked it as spam.

**Done when:**
- The suite is green, and CI is green.
- On **staging**, with the SNS subscription confirmed (SNS console shows "Confirmed"):
  - inviting a staff user at a verified address delivers the email, and the link works;
  - inviting `bounce@simulator.amazonses.com` produces an `email_suppressions` row, flags the user, and writes a `user.email_bounced` audit row;
  - re-sending to it logs `delivery suppressed` and sends nothing;
  - `complaint@simulator.amazonses.com` records a complaint suppression;
  - a password reset to a verified staff address arrives.
- Production deployed with its own configuration set and topic; one real invitation delivered.
- The runbook gains an "Email (SES)" section: configuration sets, topics, simulator addresses, how to check suppressions.

---

## Step 7 — Pending bookings and holds (model layer, UI-free)

**Goal:** the online-booking state machine with no views. A pending online appointment holds its slot with a `held` reservation inside the exclusion constraint; the guest's typed details live encrypted in `booking_requests`, not in `patients`; confirmation (digest-stored token) promotes the booking atomically and links or creates the patient by the strict rule; expiry, lazily in the booking transaction and periodically by a sweeper, frees the slot and deletes the typed details; a guest can cancel by signed link inside the cancellation window. Every transition is audited with the right actor.

### 7.1 Branch: `step/7-pending-bookings-and-holds`

### 7.2 Migrations

**Appointments learn `pending` and `expired`, and may lack a patient only while unconfirmed:**

```ruby
class AllowPendingOnlineAppointments < ActiveRecord::Migration[8.1]
  def up
    remove_check_constraint :appointments, name: "appointment_status_valid"
    add_check_constraint :appointments,
      "status IN ('pending','booked','arrived','completed','cancelled','no_show','expired')",
      name: "appointment_status_valid"
    add_check_constraint :appointments, "source IN ('staff','online')", name: "appointment_source_valid"
    change_column_null :appointments, :patient_id, true
    # No Patient row exists before confirmation (decision 6a) — and only then.
    add_check_constraint :appointments,
      "patient_id IS NOT NULL OR (source = 'online' AND status IN ('pending','expired','cancelled'))",
      name: "appointment_patient_present"
  end

  def down
    remove_check_constraint :appointments, name: "appointment_patient_present"
    change_column_null :appointments, :patient_id, false
    remove_check_constraint :appointments, name: "appointment_source_valid"
    remove_check_constraint :appointments, name: "appointment_status_valid"
    add_check_constraint :appointments,
      "status IN ('booked','arrived','completed','cancelled','no_show')", name: "appointment_status_valid"
  end
end
```

**Booking requests** (tenant-scoped). The same commit checks `config.filter_parameters`: `:name`, `:email`, `:phone`, `:birth` and `:token` already cover every new column. Say so in the PR.

```ruby
create_table :booking_requests do |t|
  t.references :appointment, null: false, foreign_key: true, index: { unique: true }
  t.references :patient, foreign_key: true          # set on confirmation: linked or created
  # Typed by an anonymous guest: PHI, encrypted, and NOT a patient record
  # until the email is proven (decision 6a). Nulled at expiry (decision 6c).
  t.string :first_name
  t.string :last_name
  t.string :email                                     # deterministic: per-email hold cap
  t.string :phone
  t.string :date_of_birth                             # ISO-8601, encrypted (Phase 1 decision)
  t.string :confirmation_token_digest, index: { unique: true }   # issued when the email is sent
  t.timestamptz :confirmed_at
  t.timestamptz :details_purged_at
  t.timestamps
end
add_tenant_scoping :booking_requests
```

**Patients** get `add_column :patients, :flagged_for_review_at, :timestamptz` (decision 6b; Step 8 builds the review screen).

### 7.3 `BookingRequest`

```ruby
# What an anonymous guest typed, held apart from the clinic's charts until
# they prove the email is theirs (decision 6a). Never .inspect or log one.
class BookingRequest < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :appointment
  belongs_to :patient, optional: true

  encrypts :email, deterministic: true   # queried: the per-email pending-hold cap
  encrypts :first_name, :last_name, :phone, :date_of_birth
  normalizes :email, with: ->(e) { e.strip.downcase.presence }

  ISO_DATE = /\A\d{4}-\d{2}-\d{2}\z/
  validates :first_name, :last_name, :email, :phone, :date_of_birth, presence: true, unless: :details_purged?
  validates :date_of_birth, format: { with: ISO_DATE }, allow_nil: true

  scope :pending_holds_for, ->(email) { where(email:).joins(:appointment).merge(Appointment.pending) }

  def self.digest(raw) = OpenSSL::Digest::SHA256.hexdigest(raw)
  def self.find_by_token(raw) = raw.present? ? find_by(confirmation_token_digest: digest(raw)) : nil

  # Called by the confirmation mailer, inside its TenantScopedJob: the raw
  # token exists only in that job's memory and in the email — never in a
  # job argument, a log, or the database. A retried send issues a fresh one.
  def issue_confirmation_token!
    raw = SecureRandom.urlsafe_base64(32)
    update!(confirmation_token_digest: self.class.digest(raw))
    raw
  end

  def details_purged? = details_purged_at.present?

  # Decision 6c. The row stays as an ids-only tombstone (with its token
  # digest), so an old link can still say "expired" rather than "invalid".
  def purge_details!
    update!(first_name: nil, last_name: nil, email: nil, phone: nil, date_of_birth: nil,
            details_purged_at: Time.current)
  end
end
```

### 7.4 `Appointment` — statuses, the shared booking core, expiry, guest cancel

Changes to `app/models/appointment.rb`. Keep the existing comments and conventions; this shows only what changes.

```ruby
belongs_to :patient, optional: true          # nil only while an online booking is unconfirmed
has_one :booking_request

enum :status, %w[pending booked arrived completed cancelled no_show expired].index_by(&:itself)

validates :patient, presence: true, unless: -> { online? && (pending? || expired? || cancelled?) }

class OutsideCancellationWindow < StandardError; end

HOLD_DURATION = 30.minutes                   # decision 5
FREES_SLOT = %w[cancelled expired].freeze    # the constraint predicate stays status <> 'cancelled'

TRANSITIONS = {
  "pending" => %w[booked cancelled expired],
  "booked"  => %w[arrived completed cancelled no_show],
  "arrived" => %w[completed cancelled]
}.freeze

# Signed guest-cancellation link (decision 5's "cancel" link). Invalid once
# the appointment is cancelled/expired or rescheduled — the block's value is
# compared at verification time.
generates_token_for :guest_cancellation do
  [ starts_at.to_i, FREES_SLOT.include?(status) ]
end

def self.book!(patient:, practitioner:, service:, starts_at:, location:, now: Time.current)
  reserve!(practitioner:, service:, starts_at:, location:, now:,
           patient:, status: "booked", source: "staff", hold_until: nil)
end

# The online entrance (Step 8 calls it). Returns the pending appointment;
# its booking_request holds the guest's typed details.
def self.book_online!(practitioner:, service:, starts_at:, location:, guest:, now: Time.current)
  reserve!(practitioner:, service:, starts_at:, location:, now:,
           patient: nil, status: "pending", source: "online", hold_until: now + HOLD_DURATION) do |appointment|
    appointment.create_booking_request!(guest)
  end
end

# The one place an appointment and its reservation are born (Phase 1 book!'s
# body, generalized). Snapshots price/duration, derives the reservation
# (held + expires_at for online), releases stale holds first, and maps
# constraint losers to Conflict. Savepoint: callers hold a transaction.
def self.reserve!(practitioner:, service:, starts_at:, location:, now:, patient:, status:, source:, hold_until:)
  resource = Resource.active.practitioner.joins(:user).merge(User.active).find_by!(user: practitioner)
  duration = service.duration_minutes_for(practitioner)
  price    = service.price_cents_for(practitioner)
  ends_at  = starts_at + duration.minutes
  span_end = ends_at + service.buffer_minutes.minutes

  appointment = nil
  transaction(requires_new: true) do
    release_stale_holds!(resource, starts_at, span_end, now)
    appointment = create!(patient:, location:, starts_at:, ends_at:, status:, source:)
    appointment.line_items.create!(service:, duration_minutes: duration, price_cents: price, position: 0)
    Reservation.derive do
      appointment.reservations.create!(resource:, starts_at:, ends_at: span_end,
                                       status: hold_until ? "held" : "booked", expires_at: hold_until)
    end
    yield appointment if block_given?
  end
  appointment
rescue ActiveRecord::StatementInvalid => e
  raise Conflict, "time conflicts with an existing booking" if conflict?(e)
  raise
end
private_class_method :reserve!

# The lazy half of expiry (plan §6): the constraint predicate can't compare
# expires_at to now(), so a dead hold keeps blocking until something flips
# it. Before inserting, expire — FULLY (decision 6c) — any stale hold
# overlapping the target span on this resource. Public (not
# private_class_method) because reschedule! calls it too.
def self.release_stale_holds!(resource, from, to, now)
  stale = resource.reservations.held.where("expires_at <= ?", now)
                  .where("starts_at < ? AND ends_at > ?", to, from).pluck(:appointment_id)
  where(id: stale).order(:id).each { |appointment| appointment.expire!(now:) }
end

# Phase 1's reschedule!, plus the same lazy release as reserve!: the
# Availability engine treats an expired hold as free, so its conflict
# suggestions offer that slot, and the move must not then collide with the
# dead hold. Each reservation releases over its own NEW span.
def reschedule!(new_starts_at, now: Time.current)
  raise InvalidTransition, "cannot reschedule a #{status} appointment" unless %w[booked arrived].include?(status)
  delta = new_starts_at - starts_at
  transaction(requires_new: true) do
    reservations.each do |r|
      self.class.release_stale_holds!(r.resource, r.starts_at + delta, r.ends_at + delta, now)
    end
    update!(starts_at: new_starts_at, ends_at: ends_at + delta)
    Reservation.derive do
      reservations.each { |r| r.update!(starts_at: r.starts_at + delta, ends_at: r.ends_at + delta) }
    end
  end
rescue ActiveRecord::StatementInvalid => e
  raise Conflict, "time conflicts with an existing booking" if self.class.conflict?(e)
  raise
end

def hold_expired?(now) = reservations.any? { |r| r.held? && r.expires_at <= now }

def transition_to!(new_status)
  unless TRANSITIONS.fetch(status, []).include?(new_status)
    raise InvalidTransition, "#{status} → #{new_status}"
  end
  was_pending = pending?
  transaction do
    update!(status: new_status)
    Reservation.derive do
      if FREES_SLOT.include?(new_status)
        reservations.each { |r| r.update!(status: "cancelled") }
      elsif was_pending && new_status == "booked"
        reservations.each { |r| r.update!(status: "booked", expires_at: nil) }
      end
    end
    # An unconfirmed booking that ends — expiry, guest cancel or staff cancel —
    # takes the typed details with it (decision 6c).
    booking_request&.purge_details! if was_pending && FREES_SLOT.include?(new_status)
  end
end

# Pending → expired. Safe to race with confirmation, the sweeper and the lazy
# release: the row lock serializes them, and the re-check turns the losers
# into no-ops. Returns true when this call expired it.
def expire!(now: Time.current)
  transaction(requires_new: true) do
    lock!   # SELECT … FOR UPDATE, then reload
    if pending? && hold_expired?(now)
      transition_to!("expired")
      Audit.record(actor: Audit::SYSTEM, action: "booking.expired", subject: self)
      true
    else
      false
    end
  end
end

def cancel_by_guest!(now: Time.current)
  transaction(requires_new: true) do
    lock!
    raise InvalidTransition, "cannot cancel a #{status} appointment" unless pending? || booked?
    raise OutsideCancellationWindow if booked? && now > starts_at - cancellation_window
    transition_to!("cancelled")
    Audit.record(actor: booking_request, action: "appointment.cancelled", subject: self,
                 metadata: { by: "guest" })
  end
end

# Resolved at cancel time from the service's current setting (guide decision).
def cancellation_window = line_items.min_by(&:position).service.effective_cancellation_window_hours.hours
```

`Staff::AppointmentsController` keeps calling `book!` and `reschedule!` unchanged. Staff bookings **and reschedules** now also release stale holds, so reception is never blocked by a dead online hold. *(Review fix, 2026-10-07: the first draft only covered `book!`, so a reschedule onto an expired-but-unswept hold conflicted, and the Step 4 suggestions offered the same slot again.)* The staff `cancel` action works on a pending appointment (`pending → cancelled` is legal) and purges its typed details through `transition_to!`. `STATUS_PROGRESSIONS` still excludes `pending → booked`: only the guest's confirmation does that.

Until Step 8 styles them, make the calendar block and the appointment page **nil-safe** for an appointment without a patient: render "Awaiting patient confirmation" instead of the name. A pending appointment must never 500 a staff page.

### 7.5 Confirmation and strict matching (decision 6b)

On `BookingRequest`:

```ruby
# :confirmed | :already_confirmed | :expired | :cancelled | :invalid
def self.confirm(raw_token, now: Time.current)
  request = find_by_token(raw_token)
  request ? request.confirm!(now:) : :invalid
end

def confirm!(now: Time.current)
  appointment.transaction(requires_new: true) do
    appointment.lock!
    case appointment.status
    when "pending"
      if appointment.hold_expired?(now)
        appointment.expire!(now:)   # confirm arrived after expiry, before the sweeper
        :expired
      else
        patient, created = match_or_create_patient!(now)
        appointment.update!(patient:)
        appointment.transition_to!("booked")
        update!(patient:, confirmed_at: now)
        Audit.record(actor: self, action: "booking.confirmed", subject: appointment,
                     metadata: { patient_created: created })
        :confirmed
      end
    when "cancelled" then :cancelled
    when "expired"   then :expired
    else :already_confirmed   # booked/arrived/completed/no_show: a double click lands here
    end
  end
end

private

# Link ONLY on exactly one active chart matching verified email + first +
# last name + date of birth, case- and whitespace-insensitive. Anything
# else — no match, a partial match, several matches — creates a new chart
# flagged for staff review. Never overwrites a chart; the guest is never
# told which happened.
def match_or_create_patient!(now)
  candidates = Patient.active.where(email:).select do |p|
    same_name?(p.first_name, first_name) && same_name?(p.last_name, last_name) &&
      p.date_of_birth == date_of_birth
  end
  return [ candidates.first, false ] if candidates.one?

  patient = Patient.create!(first_name:, last_name:, email:, phone:, date_of_birth:,
                            flagged_for_review_at: now)
  Audit.record(actor: self, action: "patient.created", subject: patient, metadata: { source: "online" })
  [ patient, true ]
end

def same_name?(a, b) = normalize_name(a) == normalize_name(b)
def normalize_name(s) = s.to_s.unicode_normalize(:nfkc).strip.gsub(/\s+/, " ").downcase
```

### 7.6 The sweeper

```ruby
# Fan-out (Phase 2 Step 7): touches only `tenants` — the boundary itself,
# no RLS, no acts_as_tenant — and enqueues one tenant-scoped job each.
class ExpirePendingBookingsJob < ApplicationJob
  def perform
    Tenant.ids.each { |tenant_id| ExpireTenantPendingBookingsJob.perform_later(tenant_id) }
  end
end

# Keeps the calendar and availability honest between bookings, and performs
# decision 6c's deletion for holds nobody raced for.
class ExpireTenantPendingBookingsJob < ApplicationJob
  include TenantScopedJob
  limits_concurrency to: 1, key: ->(tenant_id) { tenant_id }   # Solid Queue: never two sweeps per tenant

  def perform(_tenant_id)
    now = Time.current
    Appointment.pending
               .where(id: Reservation.held.where("expires_at <= ?", now).select(:appointment_id))
               .order(:id).each { |appointment| appointment.expire!(now:) }
  end
end
```

`config/recurring.yml`, in both the `production:` and `staging:` sections:

```yaml
expire_pending_bookings:
  class: ExpirePendingBookingsJob
  schedule: every minute
```

Development has no Solid Queue supervisor; run `ExpirePendingBookingsJob.perform_now` from a console when walking through expiry.

**Job meta-spec** (lands here, with the first job that is tenant-free on purpose): `spec/isolation/job_tenancy_spec.rb` eager-loads the app (`Rails.application.eager_load!`) and asserts every `ApplicationJob` descendant **defined under `app/jobs/`** includes `TenantScopedJob`, except an explicit allowlist `%w[ExpirePendingBookingsJob]` with a comment explaining why. It also checks the allowlist for stale entries, mirroring `RLS_EXEMPT_TABLES`. Filter by source file (`Object.const_source_location(job.name)&.first&.start_with?(Rails.root.join("app/jobs").to_s)`): `spec/isolation/job_isolation_spec.rb` defines `ForgetfulProbeJob` *without* the concern on purpose, and it must not trip this spec. This spec complements Step 6's guard 1. The guard checks *what* a tenant job is handed; this spec checks that every job *is* a tenant job, or is on the allowlist.

### Specs to write

- `spec/isolation/booking_request_isolation_spec.rb`: the shared example (the `create_row` chain is appointment + location + resource + user + service, all explicit).
- `spec/models/appointment_spec.rb`:
  - re-run the **pairwise transition proof** over all 7 × 7 status pairs;
  - `expired` and `cancelled` free the slot; `pending` blocks it;
  - `pending → booked` flips the reservation to `booked` with `expires_at` nil;
  - a pending appointment without a patient is valid; a staff one without a patient is not;
  - the `appointment_patient_present` constraint rejects a raw insert of a staff appointment with no patient.
- `spec/models/online_booking_spec.rb`:
  - `book_online!` creates a pending appointment with **no patient** (`Patient.count` unchanged), a held reservation expiring at `now + 30.minutes`, the line-item snapshot, and a booking request;
  - a raw `SELECT first_name, email FROM booking_requests` shows ciphertext;
  - a live hold blocks `book!` (`Conflict`) and a second `book_online!` (`Conflict`);
  - after `travel` past expiry, a new `book_online!` on the same slot succeeds and the stale appointment is `expired`, its request purged (`details_purged_at` set, PHI columns nil, token digest kept), with a `booking.expired` audit row whose actor is `System`;
  - staff `book!` over an expired hold also succeeds;
  - staff `reschedule!` onto an expired hold also succeeds, and the stale appointment is `expired` and purged; onto a **live** hold it still raises `Conflict`.
- `spec/models/online_booking_concurrency_spec.rb`: the Phase 1 Step 4 true-concurrency pattern (`use_transactional_tests = false`, a committed tenant of its own, one connection per thread, both tenant layers per thread, explicit cleanup in FK order). Two threads `book_online!` the same slot and exactly one gets the hold. Accept `Conflict` from either the exclusion or the deadlock path (§8.6 of the Phase 1 guide).
- `spec/models/booking_confirmation_spec.rb`:
  - a valid token → `:confirmed`, the appointment booked, the reservation booked, a new **flagged** patient, and the audits `patient.created` + `booking.confirmed` with actor `BookingRequest`;
  - an exact match differing only in case and spacing links the existing chart, which is not flagged and whose fields are unchanged even though the typed phone differs;
  - an email match with a different date of birth → a new flagged chart;
  - two exact matches → a new flagged chart;
  - a soft-deleted exact match is ignored;
  - a double confirm → `:already_confirmed` with exactly one patient;
  - a confirm after `expires_at` but before any sweep → `:expired`, and the appointment is expired and purged;
  - a confirm on a tombstone → `:expired`;
  - a garbage token → `:invalid`;
  - a valid token resolved **under another tenant's context** → `:invalid`;
  - `issue_confirmation_token!` rotates the digest, so the old raw token stops working.
- `spec/models/booking_confirmation_race_spec.rb`: true concurrency, confirm versus `expire!` racing at the boundary. The final state is either booked (with one patient) or expired (purged), never a mix.
- `spec/jobs/expire_pending_bookings_spec.rb`: the fan-out enqueues one job per tenant; the tenant job expires only that tenant's stale holds, leaves live ones alone, and running it twice changes nothing.
- `spec/models/guest_cancellation_spec.rb`:
  - pending: cancellable any time, and the details are purged;
  - booked: cancellable inside the window; outside it raises `OutsideCancellationWindow`;
  - completed: `InvalidTransition`;
  - `Appointment.find_by_token_for(:guest_cancellation, token)` returns nil after a cancel and after a reschedule;
  - the audit actor is the booking request, with metadata `{ by: "guest" }`.
- Audit metadata sweep: every audit row written in these specs has metadata keys only from `%w[patient_created source by starts_at practitioner_id service_id]` (extend the list deliberately when a step adds one). Never a name, email, phone, or date of birth.

### Gotchas

- **Lock, then read.** `lock!` reloads the row. Every status check in `expire!`, `confirm!` and `cancel_by_guest!` happens after it. Checking first and locking second is a race.
- **Savepoints everywhere** (`requires_new: true`). These methods run inside controller and job transactions, and a constraint loser must abort only its own savepoint.
- **No `return` inside `transaction` blocks.** Use `if`/`else` and let the block's value be the result, as above. Early-return semantics inside transactions changed across Rails versions.
- **Pass `now:` everywhere** and pin it in specs (`travel_to`). The hold boundary is exactly `expires_at <= now`; spec the exact second on both sides.
- **The token digest survives the purge.** Without it, an old link can't tell "expired" from "invalid".
- The constraint still guards everything. If you're tempted to "check the slot is free" in Ruby before `reserve!`, don't (Phase 1 Step 5 gotcha). The constraint is the check, `Conflict` is the interface.

**Done when:** the suite is green including both true-concurrency specs; the job meta-spec is green; CI green. Dev console walkthrough (under both tenant layers, documented in the PR):
- `book_online!` a slot, then staff `book!` on the same slot raises `Conflict`;
- plant an already-stale hold with `book_online!(…, now: 31.minutes.ago)`; booking the slot again succeeds, and the stale one is expired and purged;
- confirm a fresh booking with the raw token from `issue_confirmation_token!`; a flagged patient now exists.

---

## Step 8 — Public booking flow

**Goal:** wire the flow on the clinic origin: service → practitioner → slot → guest details → "check your email". Then the decision-8 confirmation email, and the confirm, expired and cancel landing pages. On the staff side: pending bookings on the calendar, online bookings marked, a dashboard of new online bookings and patients to review, and the audited merge. Booking-specific abuse protection lands in the same commits as the endpoints.

### 8.1 Branch: `step/8-public-booking-flow`

### 8.2 Routes

Inside the Step 5 public block (`scope module: :public, as: :public`):

```ruby
get  "book"              => "bookings#new",          as: :new_booking
post "book"              => "bookings#create",       as: :bookings
get  "book/check-email"  => "bookings#check_email",  as: :check_email
get  "confirmations/:token" => "confirmations#show",  as: :confirmation
post "confirmations/:token" => "confirmations#create"
get  "cancellations/:token" => "cancellations#show",  as: :cancellation
post "cancellations/:token" => "cancellations#create"
```

On the availability page (Step 5), every slot time becomes a link: `public_new_booking_path(service_id: @service.id, practitioner_id: @practitioner.id, starts_at: slot.starts_at.utc.iso8601)`. The slot travels as a UTC instant, so no zone parsing ever happens on the public path. Remove the "opens soon" banner.

### 8.3 Throttles (same commit as the endpoints)

Add to `config/initializers/rack_attack.rb`:

```ruby
BOOKING_POST = ->(req) { public_host?(req) && req.post? && req.path == "/book" }

throttle("public/bookings/ip", limit: 10, period: 10.minutes) do |req|
  req.ip if BOOKING_POST.call(req)
end

# Keyed by the HMAC digest, never the address: rack-attack's cache keys
# live in Solid Cache (the database).
throttle("public/bookings/email", limit: 5, period: 1.hour) do |req|
  if BOOKING_POST.call(req)
    email = req.params.dig("booking", "email").to_s.strip.downcase
    KeySource.email_digest(email) if email.present?
  end
end

throttle("public/tokens/ip", limit: 30, period: 10.minutes) do |req|
  req.ip if public_host?(req) && req.path.start_with?("/confirmations/", "/cancellations/")
end
```

A 429 reveals nothing about any patient: it applies whether or not the address exists anywhere.

### 8.4 The guest form

`app/models/guest_booking_form.rb`:

```ruby
# The public form (decision 7): exactly these five fields, plus a honeypot.
class GuestBookingForm
  include ActiveModel::Model
  include ActiveModel::Attributes

  attribute :first_name, :string
  attribute :last_name, :string
  attribute :email, :string
  attribute :phone, :string
  attribute :date_of_birth, :string
  attribute :website, :string   # honeypot: hidden from people, filled by bots

  validates :first_name, :last_name, presence: true, length: { maximum: 100 }
  validates :email, presence: true, length: { maximum: 254 }, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :phone, presence: true, format: { with: /\A[0-9+().\-\s]{7,25}\z/ }
  validates :date_of_birth, presence: true, format: { with: BookingRequest::ISO_DATE }
  validate :date_of_birth_plausible

  def honeypot_filled? = website.present?
  def guest_attributes = { first_name:, last_name:, email:, phone:, date_of_birth: }

  private

  def date_of_birth_plausible
    dob = Date.iso8601(date_of_birth.to_s)
    errors.add(:date_of_birth, "must be in the past") if dob >= Date.current
    errors.add(:date_of_birth, "doesn't look right") if dob < 120.years.ago.to_date
  rescue Date::Error
    errors.add(:date_of_birth, "must be a valid date") if date_of_birth.present?
  end
end
```

The form view uses `form_with model: @form, scope: :booking, url: public_bookings_path`, with `<input type="date">` for the date of birth and hidden fields for `service_id`, `practitioner_id` and `starts_at`. The honeypot is a text field `website` inside a wrapper with class `hp` (in `public.css`: `.hp { position: absolute; left: -10000px; }`), with `tabindex="-1"` and `autocomplete="off"`. **No free-text field of any kind** (decision 7).

### 8.5 `Public::BookingsController`

```ruby
module Public
  class BookingsController < BaseController
    MAX_PENDING_PER_EMAIL = 3   # slot-squatting cap

    before_action :load_slot, only: %i[ new create ]

    def new
      return render_slot_gone unless availability.available?(@starts_at)
      @form = GuestBookingForm.new
    end

    def create
      @form = GuestBookingForm.new(params.expect(booking: %i[ first_name last_name email phone date_of_birth website ]))
      # Bots fill the hidden field: answer exactly like success, create nothing.
      return redirect_to public_check_email_path if @form.honeypot_filled?
      return render :new, status: :unprocessable_entity unless @form.valid?
      # Server-side re-check (decision 4): the client's slot list is never trusted.
      return render_slot_gone unless availability.available?(@starts_at)
      # Same response as success, nothing created — never reveal why.
      if BookingRequest.pending_holds_for(@form.email).count >= MAX_PENDING_PER_EMAIL
        return redirect_to public_check_email_path
      end

      appointment = Appointment.book_online!(practitioner: @practitioner, service: @service,
                                             location: clinic_location, starts_at: @starts_at,
                                             guest: @form.guest_attributes)
      Audit.record(actor: appointment.booking_request, action: "booking.requested", subject: appointment,
                   metadata: { starts_at: appointment.starts_at.utc.iso8601,
                               practitioner_id: @practitioner.id, service_id: @service.id })
      PatientMailer.deliver_later_for(:booking_confirmation, appointment.booking_request)
      redirect_to public_check_email_path
    rescue Appointment::Conflict
      render_slot_gone   # the main case, not an edge case: the list was stale when they clicked
    end

    def check_email
    end

    private

    def load_slot
      @service      = Service.active.where(online_bookable: true).find(params[:service_id])
      @practitioner = User.bookable.find(params[:practitioner_id])
      @starts_at    = Time.iso8601(params[:starts_at].to_s)
    rescue ArgumentError
      redirect_to public_service_path(params[:service_id])
    end

    def availability
      @availability ||= Availability.new(practitioner: @practitioner, service: @service, location: clinic_location)
    end

    # "That time was just taken" + up to six nearby times from the SAME public
    # rules (lead time, horizon) — never the staff-only nearby list.
    def render_slot_gone
      date = @starts_at.in_time_zone(clinic_location.tz).to_date
      @alternatives = availability.slots(from: date, to: date)
                                  .min_by(6) { |s| (s.starts_at - @starts_at).abs }.sort_by(&:starts_at)
      render :slot_gone, status: :conflict
    end
  end
end
```

`check_email` says the same thing on every path: "If everything checks out, a confirmation email is on its way. Confirm within 30 minutes to keep your time." It doesn't echo the address.

### 8.6 The confirmation email (decision 8)

```ruby
# Decision 8: clinic name + location address, date and time, practitioner
# name, links. NEVER the service name and NEVER anything the guest typed —
# not even "Hi Jane". Inboxes are shared; previews show on lock screens.
class PatientMailer < ApplicationMailer
  def booking_confirmation(booking_request)
    @appointment = booking_request.appointment
    @tenant      = @appointment.tenant   # set first: tag_for_ses runs even when no mail is built
    # A delayed job (queue backlog, deploy restart, SMTP retry) can find the
    # booking already cancelled by staff, expired, or purged: then there is
    # nothing to confirm and no address to send to. Returning before `mail`
    # delivers nothing (verified on actionmailer 8.1.4).
    return unless @appointment.pending? && !booking_request.details_purged? &&
                  !@appointment.hold_expired?(Time.current)
    @location    = @appointment.location
    @practitioner_name = @appointment.practitioner.display_name
    @local_start = @appointment.starts_at.in_time_zone(@location.tz)
    @hold_ends   = @appointment.reservations.first.expires_at.in_time_zone(@location.tz)
    # Links point at the CLINIC's subdomain, built from configuration (Hosts),
    # never request.host and never app.
    url_options  = Hosts.url_options(Hosts.clinic(@tenant))
    @confirm_url = public_confirmation_url(token: booking_request.issue_confirmation_token!, **url_options)
    @cancel_url  = public_cancellation_url(token: @appointment.generate_token_for(:guest_cancellation), **url_options)

    mail to: booking_request.email,
         from: email_address_with_name("no-reply@openvisit.ca", @tenant.name),
         subject: "Confirm your appointment at #{@tenant.name}"
  end
end
```

The text and HTML parts show the clinic name, the location address, the date and time (e.g. `Tuesday, November 3, 2026 at 9:00 AM EST`, formatted from `@local_start`), the practitioner's name, "Confirm by <time> or the time is released", and the two links. `Tenant` gains `validates :name, format: { without: /[\r\n]/ }`: the name lands in a mail header.

Add a **pilot notice** to the public layout, controlled by `config.x.pilot_notice` (default `false` in `config/application.rb` per §2.2 item 8, because an unset key would read as truthy; `true` in production and staging): "Pilot service: please don't enter real health information." Production booking pages are for demo tenants and design partners until the managed-Postgres/KMS milestone (build order exclusions).

### 8.7 Landing pages — GET shows, POST acts

Mail scanners fetch every link (guide decision), so a GET never changes state.

- **`Public::ConfirmationsController`**
  - `show`: `@request = BookingRequest.find_by_token(params[:token])`. When it's pending and live, show clinic, address, date and time, practitioner and **service** (the clinic-origin page is where decision 8 allows full details) with a "Confirm appointment" button (POST). When it's already confirmed, expired, cancelled or invalid, render the matching page.
  - `create`: `result = BookingRequest.confirm(params[:token])` and render per result:
    - `:confirmed` / `:already_confirmed` → 200, "You're booked", with the cancel link;
    - `:expired` → 410, "This link has expired, the time has been released", with a link to the booking page;
    - `:cancelled` → 410;
    - `:invalid` → 404 "This link isn't valid". Same page for every unknown token.
- **`Public::CancellationsController`**
  - `show`: `@appointment = Appointment.find_by_token_for(:guest_cancellation, params[:token])`. It shows the details and either a "Cancel appointment" button or, when outside the window, "Please contact the clinic to cancel".
  - `create`: `cancel_by_guest!` → "Cancelled". `OutsideCancellationWindow` → 422 with the contact message. `InvalidTransition` or a nil appointment → the invalid-link page.
- Both controllers set `response.headers["Cache-Control"] = "no-store"`.
- **Audit:** any page that shows a booking's details records `appointment.viewed` with actor `appointment.booking_request`. The model methods already audit the transitions.

### 8.8 Staff side

- **Calendar:** a pending appointment renders as `.appointment.status-pending` (greyed via `calendar.css`) with the label **"Awaiting patient confirmation"** in place of a patient name. Every `source: online` appointment carries an "Online" badge. Expired and cancelled ones don't render (their reservations are cancelled).
- **Appointment page:**
  - pending: "Awaiting patient confirmation, held until HH:MM"; only the Cancel button, no patient section;
  - confirmed online: "Booked online", plus a **"Details the patient typed"** table listing the fields where the booking request differs from the chart (case- and whitespace-normalized). These are never applied to the chart (decision 6b). The page is already audited by `appointment.viewed`.
- **Dashboard** (all roles), two lists:
  - "New online bookings": `Appointment.online.where(status: %w[pending booked]).where(created_at: 7.days.ago..).order(created_at: :desc).limit(20)`, showing local time, practitioner, status and the patient's name once confirmed;
  - "Patients to review": `Patient.active.where.not(flagged_for_review_at: nil)`, sorted in memory by name. This lists patient names, so it records `patient.searched` with `{ result_count:, context: "dashboard" }`.
- **Duplicate review and merge** (all staff roles; reception runs the front desk). Migration: `add_reference :patients, :merged_into, foreign_key: { to_table: :patients }`. Add `has_many :appointments` to `Patient`. Routes, nested in `resources :patients`:
  ```ruby
  resource :review, only: %i[ show destroy ], controller: "patient_reviews"   # destroy = "Not a duplicate"
  resource :merge,  only: :create,            controller: "patient_merges"
  ```
  - `PatientReviewsController#show` (flagged patients only, otherwise 404): the patient plus candidates. Candidates are active patients sharing the email, or sharing normalized first name, last name and date of birth, computed in memory. It audits `patient.viewed` for the patient and `patient.searched` with the candidates' `result_count`. `#destroy` clears `flagged_for_review_at` and audits `patient.review_dismissed`.
  - `PatientMergesController#create`: `target = Patient.active.find(params[:into_patient_id])` (404 for foreign or deleted), then `@patient.merge_into!(target)`, which audits `patient.merged` with metadata `{ into_patient_id:, appointment_count: }`.
  - `Patient#merge_into!(target)`: in one transaction, refuse `self == target`; then `appointments.update_all(patient_id: target.id, updated_at: Time.current)`; then `BookingRequest.where(patient_id: id).update_all(patient_id: target.id)`; then `update!(deleted_at: Time.current, merged_into_id: target.id, flagged_for_review_at: nil)`. The target's fields are never touched.
  - Admin **restore** refuses a merged patient (`Patient.deleted.where(merged_into_id: nil)` in `set_deleted_patient`): restoring one wouldn't move its appointments back.

### Specs to write

- `spec/requests/public_booking_flow_spec.rb`:
  - the happy path creates a pending appointment + booking request, records `booking.requested` (actor `BookingRequest`), enqueues `TenantMailDeliveryJob`, and redirects to check-email;
  - invalid fields → 422 with errors and nothing created;
  - a `starts_at` that isn't an engine slot (5 minutes off, inside lead time, past the horizon, outside working hours) → 409 "just taken" with alternatives that are all genuine slots, and nothing created;
  - a garbage `starts_at` → redirect;
  - a foreign or non-online service and a non-bookable practitioner → 404.
- **Enumeration** (the Step 9 review leans on this spec): the response for (a) a brand-new email, (b) the email of an existing patient, (c) a suppressed email, (d) an email at the pending cap, and (e) a filled honeypot is the **same status, same redirect, same rendered check-email page**. (d) and (e) create nothing. (a)–(c) create a pending booking; the suppressed one simply never receives mail.
- **Lost race:** stub `Appointment.book_online!` to raise `Conflict` → 409 with alternatives. A real-constraint version: plant a booking at the slot between the GET and the POST.
- `spec/mailers/patient_mailer_spec.rb`:
  - the body (both parts) contains the clinic name, address, practitioner name and local time;
  - it contains **none of** the service name, the guest's first or last name, phone, or date of birth;
  - both links' host is `clinic-a.lvh.me` (the first label is the tenant), never `app.`;
  - the confirm link resolves to `public/confirmations#show`;
  - issuing the email rotated the token digest;
  - performing the delivery job for a booking that is no longer pending (staff-cancelled, expired and purged, or past `expires_at` before any sweep) delivers nothing, raises nothing, and leaves the token digest unchanged;
  - the SES tag carries the tenant.
- `spec/requests/public_confirmations_spec.rb`:
  - GET on a live token changes nothing (still pending) and shows the service name;
  - POST confirms; a second POST → already confirmed;
  - an expired token → 410;
  - an unknown token → 404, with an identical body for every unknown token;
  - clinic B's host with clinic A's token → 404;
  - responses carry `Cache-Control: no-store`.
- `spec/requests/public_cancellations_spec.rb`: GET changes nothing; POST inside the window cancels and frees the slot (`Availability` offers it again); outside the window → 422 contact message; a token after cancel or after a staff reschedule → invalid page.
- `spec/requests/rack_attack_booking_spec.rb`: the 11th booking POST from one IP in 10 minutes → 429; the 6th POST for one email in an hour (from different IPs) → 429; the 31st token-page request → 429.
- `spec/requests/staff_online_bookings_spec.rb`:
  - the calendar shows a pending booking greyed with "Awaiting patient confirmation" and the Online badge;
  - the appointment page shows the typed-versus-chart differences for a confirmed online booking;
  - staff cancel a pending booking and the request is purged;
  - the dashboard lists new online bookings and flagged patients, and audits the listing;
  - review dismiss clears the flag;
  - merge moves the appointments and booking requests, soft-deletes the duplicate, audits it, and refuses self-merge and foreign or deleted targets;
  - restore refuses a merged patient.
- `spec/system/public_booking_spec.rb` (Playwright):
  1. visit `clinic_url("clinic-a")`, pick the service, the practitioner and a slot; fill the form and submit; see the check-email page;
  2. read the delivered mail. Run the jobs inline for this spec (`around { |ex| adapter = ActiveJob::Base.queue_adapter; ActiveJob::Base.queue_adapter = :inline; ex.run; ActiveJob::Base.queue_adapter = adapter }`), and rewrite the email link's host to the Capybara server (`clinic_url("clinic-a", URI(link).path)`);
  3. open it and click "Confirm appointment"; see "You're booked";
  4. sign in as staff at `staff_url` and see the appointment on the calendar, no longer pending.

### Gotchas

- **The confirm and cancel GETs must be side-effect free.** A scanner-clicked link that confirmed bookings would quietly defeat decision 5.
- **Never build a link from `request.host` or `*_url` without explicit `Hosts.url_options`.** Mailers run in jobs, which have no request, and the default mailer host is `app.`.
- **Never echo whether something matched**, in any response, flash, page, or email. The patient-facing outcome is identical whatever happened server-side.
- **The confirmation token exists only inside the mail job.** Don't pass it through `deliver_later_for` arguments, a log line, or the database.
- **Accepted edge case: a retried send replaces the link.** If SMTP times out *after* the server accepted the message, the job retries and issues a fresh token. The guest then has two emails, and only the newer link works; the older one shows "This link isn't valid". This is rare, and the guest has a working link either way, so it's accepted for the pilot. *(Review note, 2026-10-07.)*
- `Time.iso8601` raises `ArgumentError` on garbage; it's rescued in `load_slot`. Don't use `Time.parse`, which guesses.
- The honeypot field name must not be one browsers autofill (`website` is safe; avoid `email2`, `phone2`, `address`).
- Public views still get no inline `style=` and no scripts; the CSP spec from Step 5 covers the new pages automatically, so keep it passing.

**Done when:**
- The suite is green, the system spec included. CI is green, both jobs.
- **Dev walkthrough:** book as a guest on `clinic-a.lvh.me:3000`, open the message from `tmp/mails`, confirm through the landing page, see it on the staff calendar; book another and cancel it from the email link; force a lost race (book the slot as staff between the guest's GET and POST) and see "just taken" with alternatives; a duplicate-review merge.
- **Staging,** with real SES to a verified address: the same flow end to end. Leave one booking unconfirmed for 31 minutes: the calendar shows it freed and its link says expired.

---

## Step 9 — Hardening pass and phase exit

**Goal:** a public-surface security review, abuse and race drills on staging, alerts proven from production, an isolation review over the grown schema, matured demo seeds, then staging → production and an end-to-end production smoke test with real SES. Then the exit gate.

### 9.1 Branch: `step/9-hardening-and-exit`

### 9.2 Public-surface security review (checked off in the PR body)

- **Enumeration:** the Step 8 enumeration spec passes; additionally compare by hand the full response headers and bodies for the five cases on staging. Only CSRF tokens and request ids may differ.
- **Tokens:**
  - a confirmation replayed after confirming → already confirmed;
  - after expiry → expired;
  - on another clinic's host → invalid;
  - a cancellation token after cancel or reschedule → invalid;
  - guessing is throttled (`public/tokens/ip`).
  - **Accepted (developer, 2026-10-06):** like the Phase 1 invitation token, booking tokens travel in the URL path, so Rails' `Started GET "/confirmations/…"` log line contains them (the `Parameters:` line is filtered). The developer confirmed the Phase 1 stance holds for patient-facing tokens too: accepted, with short log retention. Revisit only if log-hygiene requirements tighten; don't re-ask in Step 9.
- **XSS through every tenant-controlled field:** `spec/requests/public_xss_spec.rb` plants `<script>alert(1)</script>` and `"><img src=x onerror=alert(1)>` in the tenant name, location name and address, service name, and practitioner display name. It asserts each renders escaped on every public page **and** in both parts of the confirmation email. Invalid colours are refused at the model and the database.
- **CSP:** `curl -sI` on staging and production public pages shows the Step 5 policy.
- **Origins and cookies** (staging and production, by `curl -sI`):
  - session cookies carry no `Domain=` attribute (host-only), with `secure; httponly; samesite=lax`;
  - the public host's cookie is never sent to `app.`;
  - HSTS is present and host-only;
  - a foreign `Host:` gets 403.

### 9.3 Abuse and race drills (staging)

- **Throttles:** loop requests at the availability endpoint (61/min), booking POSTs (11 per 10 min from one IP), and the same email from two IPs (6 per hour). 429s appear at the thresholds. Paste the counts.
- **Race:** commit `script/booking_race_drill.rb`, a plain-Ruby script with no Rails, reusable in later phases. Two threads, each with its own cookie jar: GET the booking form (to collect the session cookie and CSRF token), then both POST the **same** slot at the same moment. Run it against staging. Exactly one pending appointment results; the other response is the 409 "just taken" page. Check the staff calendar, and paste the script output.

### 9.4 Alerts proven from production

- **Sentry:** `bin/kamal app exec 'bin/rails runner "begin; raise %q(phase 2 exit drill); rescue => e; Sentry.capture_exception(e); end"'`. The event arrives under `production`, and the developer inspects it for any request body, cookie or PHI.
- **Uptime:** use the monitor's "send test alert", and confirm that every production and staging host is monitored with certificate-expiry checks showing ≥ 14 days remaining. A brief `bin/kamal app stop` / `boot` drill on production is the developer's call: production holds demo data only, so a quiet-hour outage of a minute is acceptable if they want the real thing.

### 9.5 Isolation review over the grown schema

In the PR body, produce and check:

- `SELECT table_name FROM information_schema.columns WHERE column_name = 'tenant_id' AND table_schema = 'public' ORDER BY 1` against the expected list: `active_storage_attachments, active_storage_blobs, active_storage_variant_records, appointment_line_items, appointments, audit_entries, booking_requests, locations, patients, practitioner_services, recovery_codes, reservations, resources, services, shift_exceptions, shift_rules, totp_credentials, users`.
- The platform-level tables with no `tenant_id` are exactly `tenants`, `sessions` and `email_suppressions` (plus Rails' `schema_migrations` and `ar_internal_metadata`), each with its reason in a comment.
- The exemption list is still exactly `%w[users]`. Every new tenant-owned table has its `spec/isolation/*_isolation_spec.rb`. The job meta-spec's allowlist is still exactly `%w[ExpirePendingBookingsJob]`.
- One breakage drill on `booking_requests`: in a test-DB psql session, `ALTER TABLE booking_requests DISABLE ROW LEVEL SECURITY` → the suite goes red in the right places → `bin/prepare_test`.
- Sweeps (judgment applies; explain any hits):
  - `git grep -nE "deliver_later\b|deliver_now" app/` — only `deliver_later_for` and the job. Guard 2 already raises on `deliver_later`; this is the backstop, and the only check on `deliver_now`;
  - `git grep -n "request.host" app/`;
  - `git grep -nE "html_safe|raw\(" app/views app/helpers`;
  - `git grep -n "inspect\|to_json" app/ | grep -iE "patient|booking"`;
  - every encrypted column added this phase is covered by `config.filter_parameters`.
- Production check: `bin/kamal dbc` → `SELECT current_user;` is `openvisit_runtime`, and `SELECT count(*) FROM booking_requests;` with no tenant set is `0`.

### 9.6 Seeds matured

Development only, idempotent. Every varying choice is a pure function of the calendar date, never of the window position (Phase 1 Step 6 lesson):

- Fixed-date exceptions: a day off on 2026-12-24 for `practitioner`, and extra Saturday hours on 2026-11-07 for `practitioner3`.
- Branding and online-bookable services are already there (Step 5). Add a short address line to each location if Step 5 didn't.
- Two confirmed online bookings per tenant, on fixed future weekdays inside the seeded window, created through `Appointment.book_online!` followed by `booking_request.confirm!` (not through a mailer). One must type a different phone number than the chart, so the "Details the patient typed" table has something to show; one must create a new flagged patient, so the review list is non-empty. Idempotency key: `Appointment.find_by(starts_at:, source: "online")` checked before booking.
- No pending bookings in seeds: they'd expire 30 minutes after seeding.

### 9.7 Deploy and production smoke test

1. Deploy to staging and re-run the Step 8 staging flow.
2. Deploy to production (`LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 bin/kamal deploy`).
3. The developer, on production, as an anonymous visitor to `https://clinic-a.openvisit.ca`:
   - book a slot with a real, verified email address;
   - receive the SES email and check its content against decision 8;
   - confirm via the landing page;
   - as clinic-a staff, see it on the calendar ("Online", no longer pending) and the new patient in "Patients to review";
   - cancel via the email link inside the window, and see the slot offered again on the public page;
   - check the audit rows (`booking.requested`, `patient.created`, `booking.confirmed`, `appointment.viewed`, `appointment.cancelled`): ids only in the metadata;
   - clinic-b's staff see none of it.
4. Update `docs/operations-runbook.md`: every procedure this phase added, and what to do when an alert fires.

### Phase 2 exit checklist

- [ ] CI green; the suite runs as the runtime role; system specs green in the dev container and CI
- [ ] **Production runs as the runtime role:** `/up` gates on the database role, `current_user` is `openvisit_runtime` in production, and RLS returns 0 rows with no tenant set (evidence from production)
- [ ] The serving process (Puma, with Solid Queue) never holds the owner credentials, and only the entrypoint's migration step uses them (`docker exec` sessions can read them: accepted, Step 1 gotchas); `postgres` never enters an app container; staging's logins can't open production's databases
- [ ] Staging is live as its own Rails environment with its own credentials, databases and logins; the clinic-onboarding checklist has been used at least once (the staging tenants)
- [ ] Sentry receives scrubbed events from both environments (scrubber spec green); uptime and certificate monitors cover every served host; alerts proven from production
- [ ] Every new tenant-owned table goes through `add_tenant_scoping` with its isolation spec; the exemption list is still `%w[users]`; Active Storage is tenant-scoped with its generic routes off; one breakage drill re-verified this phase
- [ ] Working hours are DST-correct (spec'd on both transition dates); calendar shading matches; overlapping blocks are impossible by constraint
- [ ] The availability engine has a fixed query budget, is adversarially spec'd, and is isolated at both layers; staff get conflict suggestions, buffer tails, and the out-of-hours confirmation
- [ ] The public surface is branded, JavaScript-free and under a strict CSP; every anonymous endpoint is throttled (host-wide baseline + targeted); public pages never read patient data except behind a valid token
- [ ] Email goes through SES via `TenantMailDeliveryJob` only; every message is tenant-tagged; bounce/complaint webhook signature-verified; suppressions digest-keyed; bounced addresses surfaced to staff
- [ ] Holds are inside the constraint (concurrency spec + staging race drill: exactly one); lazy release + sweeper; expiry purges typed details; confirmation idempotent and race-safe; strict matching with flagged review and an audited merge
- [ ] Patient email follows decision 8 (spec'd); links on the clinic origin; GET never acts
- [ ] Enumeration-safe responses (spec'd + staging comparison); XSS spec over every tenant-controlled field
- [ ] Deployed to staging and production; **one anonymous booking taken from slot to SES email to confirmed appointment on the production staff calendar**
- [ ] Phase 3 entry notes recorded: "any available practitioner", a per-practitioner online-booking toggle, the KMS + managed-Postgres milestone before real PHI, the "Before real clinics" list at the end of this guide, and anything deferred during the steps
- [ ] No secrets in Git history (re-scan, including the new `.kamal/secrets*` files and `config/credentials/`)

When every box is checked, Phase 2 is complete: a clinic has a public booking page whose every guarantee was real in production and proven bare before the public could use it.

---

## What this guide deliberately leaves out

The build order's exclusion list stands in full: reminders, SMS, CASL, intake forms, patient accounts and portal, self-reschedule, staff social login, "any available practitioner", wildcard TLS, waitlist, rooms and equipment, rich shift management, recurring series, bring-your-own-domain, managed Postgres and KMS, and platform billing. Additions from writing this guide:

- **A per-practitioner "show on the public page" toggle.** Plan §6 anticipates it. In Phase 2 a clinic controls exposure per service, and a practitioner with no working hours never appears publicly. Additive later.
- **Staff confirming a pending booking on the patient's behalf** (a patient phones instead of clicking). Staff can cancel a pending booking and book it as a normal staff appointment. A one-click "confirm for patient" needs an identity-verification story first.
- **Image variants for logos and multi-location public pages.** Both are UI and work later, not schema changes.

### Before real clinics (deferred from the 2026-10-07 review)

Real findings that don't matter while production holds only resettable demo data. Each needs doing before the first real clinic onboards, at the latest alongside the KMS + managed-Postgres milestone:

- **`bin/provision_db_roles` accepts an empty password.** `\if :{?owner_pw}` only catches an unset variable, and `-e OWNER_PW='$VAR'` passes an empty string when the Mac variable is unset; an empty value passes the guard (verified against `postgres:17`). PostgreSQL stores `PASSWORD ''` as NULL, so a re-run would leave the live logins unable to authenticate. Fix: `${VAR:?}` in the documented commands, plus a non-empty/minimum-length check in the SQL.
- **No recovery when the first admin's invitation email never arrives.** From Step 6, `tenants:bootstrap` no longer prints the link (SES sandbox, a typo, a suppressed address). Fix: an operator task such as `tenants:reinvite[subdomain,email]`, for invitation-pending admins only.
- **The expiry sweeper runs a whole tenant in one transaction.** One failing `expire!` rolls back every expiry and purge for that tenant, every minute. Fix: rescue and report each appointment's failure (`Rails.error.report`) so the rest commit.
- ~~**The `/up` role check ignores TRUNCATE**, which row-level security doesn't govern. Fix: fail if the runtime login holds TRUNCATE on any public table.~~ **Done in Step 1** (2026-11-16 review; see "Step 1 decisions").
- **The `/up` role check doesn't catch the runtime login being a member of another role** (found in the PR #46 review, 2026-11-16). After a manual `GRANT openvisit_owner TO openvisit_runtime`, for example to work around a permissions error, the runtime login inherits the owner's rights: it can switch off FORCE RLS or `SET ROLE` to the BYPASSRLS owner, and `/up` still says `ok`. Fix: also fail if the runtime login has any row in `pg_auth_members`, since it should belong to no role.
- **Tenant context is set up in four places** (`ApplicationController#with_tenant`, `TenantScopedJob`, `TenantBootstrap`, Step 6's `TenantContext`). Fix: introduce `TenantContext` in one place and delegate the others to it, under the existing isolation specs. This touches the isolation layer, so it's the developer's call.
