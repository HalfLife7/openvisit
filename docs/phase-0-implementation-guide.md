# Phase 0 — Implementation Guide

Detailed, step-by-step instructions for executing `phase-0-build-order.md`. Written to be used **with an AI coding assistant working in the project folder** — each step states its goal, exact actions, verification, and a "done when" gate.

---

## Instructions for the AI assistant (read first)

You are helping build **Phase 0 of a multi-tenant healthcare scheduling SaaS** (Rails 8, PostgreSQL, Hotwire). Patient data isolation is the entire point of this phase. Follow these rules strictly:

1. **Work one step at a time, in order.** Do not start a step until the previous step's "Done when" gate passes. Do not combine steps.
2. **Run the test suite after every change.** Never proceed on a red suite.
3. **Never weaken a test to make it pass** — especially the isolation tests in Step 6. If an isolation test fails, the *implementation* is wrong. Fix the implementation.
4. **Never remove or bypass**: RLS policies, `FORCE ROW LEVEL SECURITY`, the two-database-role setup, `acts_as_tenant` scoping, or the fail-closed behavior when no tenant is set. If any of these blocks you, stop and explain the conflict to the developer instead of working around it.
5. **Never commit secrets.** `config/master.key`, `.kamal/secrets` values, and any `.env` files stay out of Git. Check `.gitignore` covers them before every commit.
6. **All timestamps are `timestamptz`** (Rails default `datetime` with Postgres is fine). All tenant-owned tables get `tenant_id` via the migration helper from Step 5 — never by hand.
7. **When uncertain, ask the developer** rather than guessing — particularly for anything touching isolation, encryption, auth, or deploys.
8. Keep commits small and messages descriptive; one logical change per commit.

**Naming used throughout:** the app is called `openvisit` and the domain `openvisit.ca`. Substitute the real names consistently.

---

## Step 1 — New app, Git, CI

### 1.1 Generate the app

```bash
ruby -v    # ensure a current Ruby (3.3+)
rails -v   # ensure Rails 8.x

rails new openvisit --database=postgresql
cd openvisit
git add -A && git commit -m "rails new (Rails 8, Postgres)"
```

Rails 8 generates a `Dockerfile`, `.github/workflows/ci.yml`, Kamal config (`config/deploy.yml`), and Solid Queue/Cache/Cable by default. Keep all of it.

### 1.2 Database config — pooling-safe from day one

Edit `config/database.yml`. Add `prepared_statements: false` to the default block (required for transaction-mode PgBouncer later; negligible cost now):

```yaml
default: &default
  adapter: postgresql
  encoding: unicode
  prepared_statements: false
  pool: <%= ENV.fetch("RAILS_MAX_THREADS") { 5 } %>
```

```bash
bin/rails db:create
bin/rails db:migrate
git add -A && git commit -m "Postgres config: prepared_statements false (pooling-safe)"
```

### 1.3 CI against real Postgres

Open `.github/workflows/ci.yml` (Rails 8 generated it). Confirm the test job includes a **Postgres service container**; if not, ensure it looks like:

```yaml
  test:
    runs-on: ubuntu-latest
    services:
      postgres:
        image: postgres:17
        env:
          POSTGRES_USER: postgres
          POSTGRES_PASSWORD: postgres
        ports: ["5432:5432"]
        options: --health-cmd="pg_isready" --health-interval=10s --health-timeout=5s --health-retries=3
    env:
      DATABASE_URL: postgres://postgres:postgres@localhost:5432
    steps:
      - uses: actions/checkout@v4
      - uses: ruby/setup-ruby@v1
        with: { bundler-cache: true }
      - run: bin/rails db:setup
      - run: bin/rails test
```

Push to GitHub; confirm the workflow runs green.

**Done when:** repo on GitHub; CI green on a trivial test; `prepared_statements: false` committed.

---

## Step 2 — Deploy hello-world via Kamal

> Developer does the account/DNS parts; the assistant does the config/code parts.

### 2.1 Infrastructure (developer)

1. DigitalOcean droplet: **Toronto (TOR1)**, Ubuntu LTS, **1–2 GB RAM** to start. Add your SSH key.
   - Prefer 2 GB — 1 GB gets tight once Postgres and overlapping old/new containers (mid-deploy) are both resident.
   - Regular/shared CPU is fine; not CPU-bound at this phase.
   - Enable the free **Improved Metrics and monitoring** add-on — memory/CPU graphs + alerting, negligible overhead.
   - Optional startup script, OS-level only (never Docker/Rails — Kamal owns that), e.g. a swapfile:
     ```bash
     #!/bin/bash
     fallocate -l 1G /swapfile
     chmod 600 /swapfile
     mkswap /swapfile
     swapon /swapfile
     echo '/swapfile none swap sw 0 0' >> /etc/fstab
     ```
     Runs once on first boot only.
   - To check memory during a deploy: `watch -n 2 free -h` (the `available` column) or `docker stats` in one pane while `bin/kamal deploy` runs in another; `dmesg -T | grep -i "killed process"` reveals a past OOM kill.
2. DNS for `openvisit.ca`: `A` records for `@`, `app`, and a wildcard `*` → droplet IP.
   - Delete the registrar's default ALIAS record on `@` (parking page) — it conflicts with the new `A` record.
   - Verify from your local machine, not the droplet:
     ```bash
     dig +short openvisit.ca
     dig +short app.openvisit.ca
     dig +short random.openvisit.ca   # tests the wildcard
     ```
3. A container registry (GitHub Container Registry `ghcr.io` is simplest).
   - GitHub PAT (classic) with `write:packages` scope. GHCR creates `ghcr.io/<username>/openvisit` automatically on first push, private by default — no manual setup.
   - `deploy.yml`/`.kamal/secrets` only reference the env var name; the actual `KAMAL_REGISTRY_PASSWORD` must be exported wherever `bin/kamal deploy` runs. Uncomment `KAMAL_REGISTRY_PASSWORD=$KAMAL_REGISTRY_PASSWORD` in `.kamal/secrets` (shipped commented out).
   - **This project deploys from the Mac, not the dev container** — avoids mounting the Docker socket (root-equivalent host access) and SSH-agent forwarding. Means the Mac needs its own Ruby/Bundler matching `.ruby-version`: macOS's system Ruby is too old, so install a version manager (mise) + the pinned Ruby, plus `brew install libyaml` (needed for the `psych` gem).

### 2.2 Minimal landing page

```bash
bin/rails generate controller Home index
```

Set `root "home#index"` in `config/routes.rb`. Put one line of static text in the view.

### 2.3 Kamal config

Edit `config/deploy.yml` (adjust names):

```yaml
service: openvisit
image: <ghcr-user>/openvisit

servers:
  web:
    - <droplet-ip>

proxy:
  ssl: true
  host: openvisit.ca   # start with the apex; wildcard/subdomain TLS below

registry:
  server: ghcr.io
  username: <ghcr-user>
  password:
    - KAMAL_REGISTRY_PASSWORD

env:
  secret:
    - RAILS_MASTER_KEY

accessories:
  db:
    image: postgres:17
    host: <droplet-ip>
    port: "127.0.0.1:5432:5432"
    env:
      secret:
        - POSTGRES_PASSWORD
    directories:
      - data:/var/lib/postgresql/data
```

Put secrets in `.kamal/secrets` (reads from ENV; **never commit real values**):

```
KAMAL_REGISTRY_PASSWORD=$KAMAL_REGISTRY_PASSWORD
RAILS_MASTER_KEY=$(cat config/master.key)
POSTGRES_PASSWORD=$POSTGRES_PASSWORD
```

> Self-managed Postgres in a container is the **dev/demo** stance (per plan §2). Production with real PHI moves to DO Managed Postgres — revisit then.
>
> **TLS note:** Kamal's built-in proxy does per-host Let's Encrypt certs (HTTP-01), which is fine for `openvisit.ca` and `app.openvisit.ca`. Wildcard subdomain TLS (`*.openvisit.ca`) needs DNS-01 — the simplest path is putting the wildcard behind a proxy that automates it (e.g. Cloudflare in front, or Traefik/Caddy with a DO DNS plugin). For Phase 0, TLS on apex + `app.` is sufficient; wildcard TLS must be solved before the public booking surface ships (Phase 2). Record this as a known TODO.

### 2.4 First deploy

```bash
export KAMAL_REGISTRY_PASSWORD=...   # and POSTGRES_PASSWORD
bin/kamal setup     # first time
bin/kamal deploy    # every time after
```

Point `DATABASE_URL` at the accessory DB via `env` in `deploy.yml` when wiring the app to it.

**Done when:** `https://openvisit.ca` serves the landing page with valid TLS; a second `bin/kamal deploy` completes uneventfully; no secrets in Git history.

---

## Step 3 — Tenant model + subdomain resolution + two-tenant seed

### 3.1 Tenant model

```bash
bin/rails generate model Tenant name:string subdomain:string:uniq
```

In the migration, add `null: false` to both columns. In the model:

```ruby
class Tenant < ApplicationRecord
  validates :name, presence: true
  validates :subdomain, presence: true, uniqueness: true,
    format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, message: "lowercase letters, numbers, hyphens" }
  RESERVED = %w[www app api admin mail booking assets].freeze
  validate { errors.add(:subdomain, "is reserved") if RESERVED.include?(subdomain) }
end
```

### 3.2 Resolve tenant from subdomain (public surface)

`app/controllers/concerns/tenant_resolvable.rb`:

```ruby
module TenantResolvable
  extend ActiveSupport::Concern

  included do
    before_action :resolve_tenant_from_subdomain
  end

  private

  def resolve_tenant_from_subdomain
    sub = request.subdomains.first
    return if sub.blank? || sub == "app"   # app.openvisit.ca = staff surface (Step 7)
    @current_tenant = Tenant.find_by(subdomain: sub)
    head :not_found and return if @current_tenant.nil?
  end
end
```

Include it in `ApplicationController`. For local dev, `lvh.me` resolves to 127.0.0.1, so `clinic-a.lvh.me:3000` works with zero setup; add `config.hosts << ".lvh.me"` in `config/environments/development.rb`.

### 3.3 Seed TWO tenants — permanent fixture of dev life

`db/seeds.rb`:

```ruby
Tenant.find_or_create_by!(subdomain: "clinic-a") { |t| t.name = "Clinic A (Dev)" }
Tenant.find_or_create_by!(subdomain: "clinic-b") { |t| t.name = "Clinic B (Dev)" }
```

```bash
bin/rails db:seed
```

Add a trivial per-tenant page (e.g. Home shows `@current_tenant.name` when present) so `clinic-a.lvh.me:3000` and `clinic-b.lvh.me:3000` visibly differ.

**Done when:** both subdomains render their own tenant's name; unknown subdomain → 404; seeds are idempotent (safe to run twice).

---

## Step 4 — Application-level scoping with acts_as_tenant

### 4.1 Install and configure fail-loud

```bash
bundle add acts_as_tenant
```

`config/initializers/acts_as_tenant.rb`:

```ruby
ActsAsTenant.configure do |config|
  config.require_tenant = true   # queries with no tenant set RAISE — never silently unscoped
end
```

### 4.2 Set tenant in the request cycle

In the concern from Step 3, wrap the request:

```ruby
def resolve_tenant_from_subdomain
  # ... find @current_tenant as before ...
  ActsAsTenant.current_tenant = @current_tenant
end
```

(For controllers/tests that legitimately run without a tenant — health checks, tenant signup — use `ActsAsTenant.without_tenant { ... }` explicitly. Explicit is the point.)

### 4.3 Background jobs must set tenant explicitly

`app/jobs/concerns/tenant_scoped_job.rb`:

```ruby
module TenantScopedJob
  extend ActiveSupport::Concern

  included do
    # Convention: first argument of a tenant-scoped job is tenant_id
    around_perform do |job, block|
      tenant = Tenant.find(job.arguments.first)
      ActsAsTenant.with_tenant(tenant) { block.call }
    end
  end
end
```

Every future tenant-touching job includes this. A job that forgets gets caught by `require_tenant` raising — that's the fail-loud net working.

### 4.4 Prove it on a scratch model

Create a throwaway `Note` model (`tenant_id:references content:string`), add `acts_as_tenant(:tenant)`, and in console verify: with tenant A set you only see A's notes; with no tenant set, querying **raises**. Keep `Note` — Step 6's tests will use it, and it becomes the RLS guinea pig in Step 5.

**Done when:** `require_tenant` is on; request cycle sets/clears tenant; job concern exists; unscoped query raises in console.

---

## Step 5 — RLS backstop (two roles, SET LOCAL, migration helper)

### 5.1 Two database roles — this is the step most setups silently get wrong

RLS **does not apply to the table owner** unless forced, and never to superusers. Create a runtime role distinct from the migration/owner role. Run as the DB superuser (dev: `psql openvisit_development`):

```sql
-- Runtime role Rails connects as (no DDL rights, not the table owner)
CREATE ROLE openvisit_runtime LOGIN PASSWORD 'devpassword' NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
GRANT CONNECT ON DATABASE openvisit_development TO openvisit_runtime;
GRANT USAGE ON SCHEMA public TO openvisit_runtime;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO openvisit_runtime;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO openvisit_runtime;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO openvisit_runtime;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT USAGE ON SEQUENCES TO openvisit_runtime;
```

Wire it up: **runtime** connection uses `openvisit_runtime`; **migrations** run with the owner role. Simplest arrangement: `database.yml` username = `openvisit_runtime`; run migrations with the owner via env override:

```bash
DATABASE_URL=postgres://owner_user:pass@localhost/openvisit_development bin/rails db:migrate
```

Add `bin/migrate` wrapping that so it's one memorable command. Mirror the same two-role setup in CI (create the role in a setup step) and on the droplet.

### 5.2 Migration helper — so no future table can forget RLS

`lib/migration_helpers/tenant_scoped.rb` (require it from `ApplicationRecord`'s migration base or directly in migrations):

```ruby
module MigrationHelpers
  module TenantScoped
    # Adds tenant_id, index, RLS enable+force, and the tenant policy in one call.
    def add_tenant_scoping(table)
      add_reference table, :tenant, null: false, foreign_key: true unless column_exists?(table, :tenant_id)
      execute <<~SQL
        ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY;
        ALTER TABLE #{table} FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON #{table}
          USING (tenant_id = NULLIF(current_setting('app.current_tenant', true), '')::bigint)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.current_tenant', true), '')::bigint);
      SQL
    end
  end
end
```

Why this is fail-closed: `current_setting(..., true)` returns NULL when unset; `NULLIF` handles empty string; a NULL comparison matches **no rows**. Unset tenant = zero rows, never all rows. `WITH CHECK` blocks *writes* with a foreign `tenant_id`, not just reads. `FORCE` makes even the owner obey — belt and suspenders on top of the two-role split.

Write a migration applying `add_tenant_scoping :notes` to the scratch model.

### 5.3 SET LOCAL per request and per job

RLS needs `app.current_tenant` set **transaction-locally** (survives PgBouncer transaction mode; plan §2). Extend the tenant plumbing so both layers are set together. In `ApplicationController`:

```ruby
around_action :with_tenant_transaction

private

def with_tenant_transaction(&block)
  if @current_tenant
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL",
        [@current_tenant.id.to_s]
      )
      ActsAsTenant.with_tenant(@current_tenant, &block)
    end
  else
    yield
  end
end
```

Notes: `set_config(name, value, is_local: true)` is the parameterizable form of `SET LOCAL` (never string-interpolate the tenant id). Wrapping the request in a transaction is the simple correct Phase 0 approach; if a long-running endpoint ever makes that painful, scope the transaction tighter *for that endpoint* — don't drop the pattern. Update `TenantScopedJob` to do the same transaction + `set_config` around `block.call`.

**Done when:** connecting as `openvisit_runtime` with no setting returns **zero** notes; with `set_config` for tenant A returns only A's; an INSERT carrying tenant B's id while set to A is **rejected**; migrations still run via the owner role.

---

## Step 6 — The boundary-crossing test suite

This suite is Phase 0's deliverable. Create `test/isolation/` (or `spec/isolation/`) and implement **all** of the following.

### 6.0 Test data via FactoryBot (adopted at this step)

Add `factory_bot_rails` to the `:development, :test` Gemfile group and include `FactoryBot::Syntax::Methods` in `test_helper.rb`. From this step on, **tenant-owned test records are built with factories, not fixtures**, for two reasons:

- Factories write through the real application path — validations, `acts_as_tenant` callbacks, and RLS as the runtime role — so creating test data itself exercises the layers this suite proves. Fixtures bulk-insert with raw SQL and bypass all of it.
- Each test states its own data (`create(:note, tenant: clinic_a)`) instead of leaning on a shared YAML pool.

**Factory discipline (load-bearing):** a tenant-owned factory must **never invent a tenant silently**. `create(:note)` without an explicit `tenant:` (or an ambient `ActsAsTenant.current_tenant`) must raise, not conjure its own `Tenant` — a factory that silently defaults the tenant is the test-suite equivalent of an unscoped query. Keep factories flat: no association chains that create records for other tenants as a side effect.

The two existing `Tenant` fixtures (`clinic_a`, `clinic_b`) stay — tenants are the isolation boundary itself, not data crossing it, and the fixtures mirror the dev seeds. Deliberately *wrong* rows (e.g. planting tenant-B data to prove reads are blocked) are written with explicit raw SQL in the test, never via a factory default.

Setup for the suite: the two tenant fixtures, one factory-built `Note` each.

```ruby
# Conceptual checklist — implement each as a real test:

# 1. ORM scoping: with tenant A set, Note.all returns only A's notes.

# 2. Raw SQL is caught by RLS (acts_as_tenant can't scope raw SQL):
#    Within a transaction + set_config(A): SELECT * FROM notes returns only A's rows.

# 3. RLS alone (app layer deliberately disabled):
#    ActsAsTenant.without_tenant do
#      in a transaction with set_config(A): raw SQL still returns only A's rows.
#    end

# 4. Fail closed: in a transaction with NO set_config, raw SELECT returns ZERO rows.

# 5. App layer fail-loud: with no tenant set, Note.all RAISES (require_tenant).

# 6. Write protection: with set_config(A), INSERT INTO notes (tenant_id, ...) VALUES (B.id, ...)
#    raises an RLS violation. Same for UPDATE moving a row to tenant B.

# 7. Job safety: a TenantScopedJob performs correctly for tenant A;
#    a tenant-touching job WITHOUT the concern raises (require_tenant catches it).

# 8. Full-request level (integration test):
#    GET http://clinic-a.lvh.me/... never contains tenant B's data;
#    unknown subdomain → 404.
```

Two testing gotchas: (a) tests must run **as the runtime role**, not the owner — otherwise RLS silently isn't exercised and the suite proves nothing (configure the test DB connection accordingly, and consider one meta-test asserting `SELECT current_user` = runtime role); (b) Rails transactional test wrapping interacts with your per-request transactions — `set_config(..., is_local: true)` inside the test transaction still behaves correctly, but verify test 4 genuinely runs with no leftover setting.

Add the suite to CI. From this point, **these tests are load-bearing: they are never weakened, skipped, or "temporarily" disabled.**

**Done when:** all eight pass locally and in CI as the runtime role; deliberately breaking a policy (e.g. dropping FORCE RLS locally) makes the right tests fail, proving they detect regressions.

---

## Step 6.5 — Switch the suite to RSpec (added 2026-07-07)

> Completed immediately after Step 6, while the suite was 29 tests — the cheapest it would ever be. This section records what was done and why, so the decision isn't re-litigated later.

### Why

1. **Developer familiarity.** The isolation suite is the artifact this codebase's safety rests on; it should be in the dialect the developer thinks and reviews in. This guide always permitted either framework (`test/isolation/` *or* `spec/isolation/`).
2. **Shared examples fit the roadmap.** Every future tenant-owned table (`patients`, `appointments`, …) should run the same boundary checklist. RSpec's `it_behaves_like "a tenant-isolated table"` makes that a three-line addition per model — build that shared example when the *second* tenant-owned table arrives.
3. **It dissolved a known hazard.** Minitest's `parallelize` would, past 50 tests, fork workers that each create `openvisit_test-N` databases as the connecting user — the runtime role, which is deliberately `NOCREATEDB`. RSpec doesn't auto-parallelize. If the suite ever gets slow, adopt `parallel_tests`, whose databases are provisioned by explicit rake tasks — run those as the owner and re-grant, extending the `bin/prepare_test` pattern. Never solve it by giving the runtime role DDL.

### What changed

- `rspec-rails` in the `:development, :test` group; suite lives under `spec/` (`bin/rspec` to run it).
- All 30 Minitest tests ported 1:1 — same assertions, same helpers, same runtime-role requirement. (Count became 29: the scaffold home-controller test is subsumed by request specs asserting `GET /` on apex, staff, and tenant hosts.)
- Factories, the two Tenant fixtures (`config.global_fixtures = :all`), and `TenantRlsHelpers` moved under `spec/`; the §6.0 factory discipline is unchanged.
- CI: the test job runs `bin/rspec --exclude-pattern "spec/system/**/*_spec.rb"`; the system-test job runs `bin/rspec spec/system` (empty until Step 7's system specs). DB preparation and role setup are untouched — DDL as owner, specs as `openvisit_runtime`.
- Note: Rails' default `.gitignore` ignores `.rspec` (personal-preferences file). That's fine because every spec requires `rails_helper` explicitly; don't rely on `.rspec` for anything load-bearing.

### Done when (met 2026-07-07)

Ported suite green locally and in CI as the runtime role, **and** the Step 6 breakage drills re-run against the RSpec suite with identical detection: `NO FORCE` → exactly the pg_class meta-spec fails; `DISABLE RLS` → exactly the RLS-dependent specs fail; `DROP POLICY` → default-deny blocks even test-data setup. A port that had silently stopped exercising RLS would have shown up here — that's why the drills are part of the gate, not optional.

---

## Step 7 — Staff auth: sessions, TOTP, recovery codes

### 7.1 Base authentication

```bash
bin/rails generate authentication   # Rails 8 built-in: User, Session, passwords, mailers
```

Adapt the generated `User` to the tenant world: `users.tenant_id` (via the Step 5 helper — users are tenant-scoped), `role` enum (`admin`, `practitioner`, `reception`), and uniqueness of email **scoped to tenant** (per-clinic accounts; plan §5). Staff log in on the flat `app.` surface: after authentication, the session's tenant comes from `user.tenant_id` — set both layers (ActsAsTenant + `set_config`) from the session, reusing the Step 5 wrapper with `@current_tenant = current_user&.tenant`.

### 7.2 TOTP

```bash
bundle add rotp
```

- `users.otp_secret` — **encrypted** column (first real use of Step 8's encryption; fine to circle back and encrypt it then), `otp_required` boolean default false until enrollment completes.
- Enrollment: generate `ROTP::Base32.random`, show QR of `ROTP::TOTP.new(secret, issuer: "openvisit").provisioning_uri(user.email)`, confirm one valid code before flipping `otp_required`.
- Login becomes two steps: password → (session holds `pending_user_id`, NOT authenticated) → TOTP verify with `ROTP::TOTP.new(secret).verify(code, drift_behind: 30)` → full session. Enforce `otp_required` for all staff before Phase 1 data exists.

### 7.3 Recovery codes

- On enrollment: generate 10 codes (`SecureRandom.alphanumeric(12)` grouped for readability), display **once**, store only `BCrypt::Password.create(code)` digests in a `recovery_codes` table (`user_id`, `code_digest`, `used_at`).
- At the TOTP step, accept a recovery code as the second factor: match against unused digests, mark `used_at`, warn when ≤ 3 remain, allow regeneration (deletes old set).
- Admin 2FA-reset path: allowed, but requires an admin role, and **must** write an audit record (Step 8) — it's the social-engineering surface.

**Done when:** a staff user can log in with password + TOTP; a recovery code works exactly once; unauthenticated users can't reach any `app.` page; system tests cover the happy path and a wrong-code path.

### Step 7 decisions (recorded 2026-07-07)

Implementing 7.1 as written hit a contradiction: `users` scoped "via the Step 5 helper" installs a **fail-closed** RLS policy, but staff log in on the flat `app.` surface where the tenant is only known *after* the user row is read — under that policy, the login lookup sees zero rows and nobody can ever sign in. Resolution (developer decision, "Option 3 hybrid"):

- **`users` is the single sanctioned RLS exemption.** It keeps `tenant_id`, `acts_as_tenant` + `require_tenant` (every pre-tenant auth lookup is an explicit `ActsAsTenant.without_tenant` site), and per-tenant email uniqueness — but no RLS policy, because authentication is inherently a pre-tenant operation (login by email, password-reset by token, later OAuth by uid). The generalized meta-spec in `spec/isolation/database_environment_spec.rb` carries the exemption list; adding to it must be a deliberate, reviewed decision.
- **Second-factor secrets never live on `users`.** `otp_secret` moved into `totp_credentials` and recovery-code digests into `recovery_codes`, both created via `add_tenant_scoping` (full fail-closed RLS). Both are only ever read after the tenant is known — enrollment is authenticated, and the TOTP challenge already knows the pending user's tenant from the password step. What the exemption concedes to a compromised app layer is emails + bcrypt digests, not usable MFA secrets.
- **`sessions` is global** (unguessable id from a signed cookie; the session's user resolves the tenant for the request).
- **Admin 2FA-reset is deferred to Step 8**: it must write an audit record, and the audit table arrives there. Enrollment/regeneration flows exist; the admin path does not yet.
- `otp_secret` is plaintext until Step 8's `KeySource` seam (the circle-back 7.2 already sanctioned).

---

## Step 8 — Audit + encryption skeletons

### 8.1 Append-only audit log

```bash
bin/rails generate model AuditEntry tenant:references actor_type:string actor_id:bigint action:string subject_type:string subject_id:bigint metadata:jsonb occurred_at:datetime
```

- Apply tenant scoping via the helper. In the model: `acts_as_tenant(:tenant)` and `readonly?` returning true after create (no updates via ORM).
- **Database-level append-only** (the part that actually matters): revoke mutation from the runtime role —

```sql
REVOKE UPDATE, DELETE ON audit_entries FROM openvisit_runtime;
```

Now even compromised app code cannot rewrite history.
- Clean interface, `app/models/audit.rb`:

```ruby
module Audit
  def self.record(actor:, action:, subject: nil, metadata: {})
    AuditEntry.create!(
      actor_type: actor.class.name, actor_id: actor.id,
      action:, subject_type: subject&.class&.name, subject_id: subject&.id,
      metadata:, occurred_at: Time.current
    )
  end
end
```

- Wire the first real events: `login.succeeded`, `login.failed_totp`, `recovery_code.used`, `two_factor.admin_reset`. **Convention from here on: every controller action that reads or writes patient data calls `Audit.record` — added as each feature is built, never retrofitted.**

### 8.2 Encryption behind a key-provider seam

```bash
bin/rails db:encryption:init   # paste output into credentials (bin/rails credentials:edit)
```

`config/initializers/encryption.rb` — the seam that makes the later KMS move (plan §5) a provider swap instead of a re-encryption scramble:

```ruby
# All key material flows through this one seam. Phase 0: Rails credentials.
# Later: swap the body to fetch from KMS envelope keys — call sites unchanged.
module KeySource
  def self.active_record_encryption
    Rails.application.credentials.active_record_encryption
  end
end

Rails.application.config.active_record.encryption.tap do |enc|
  keys = KeySource.active_record_encryption
  enc.primary_key            = keys.primary_key
  enc.deterministic_key      = keys.deterministic_key
  enc.key_derivation_salt    = keys.key_derivation_salt
end
```

Prove it end-to-end on real fields: encrypt `users.otp_secret` (non-deterministic) and add a scratch deterministic field (or plan for `patients.email` later) —

```ruby
encrypts :otp_secret
encrypts :lookup_email, deterministic: true   # deterministic = queryable with `where`
```

Verify in `psql` that stored values are ciphertext, that the model reads them transparently, and that `where(lookup_email: ...)` works on the deterministic field. Ensure production's `RAILS_MASTER_KEY` flows only through Kamal secrets.

**Done when:** audit entries are written by the auth events and are database-immutable (an UPDATE as the runtime role fails); encrypted fields round-trip; deterministic lookup works; a test covers audit immutability.

### Step 8 decisions (recorded 2026-07-07)

- **The REVOKE alone is not enough — it must also live in `bin/setup_db_roles`.** Grants don't survive `structure.sql` (`pg_dump -x`), and the script's blanket `GRANT ... ON ALL TABLES` after every test-DB rebuild would silently re-grant UPDATE/DELETE on `audit_entries`. The script now re-applies the revoke after its grants (guarded for pre-migration runs), and privilege meta-specs in `spec/isolation/audit_append_only_spec.rb` are the net that catches a future re-grant.
- **CI stays keyless by design.** `RAILS_MASTER_KEY` lives in dev and Kamal secrets, never GitHub. The `KeySource` seam falls back to fixed throwaway keys **in the test environment only** and raises at boot anywhere else — verified by running the suite with `config/master.key` moved aside. If real-key CI is ever wanted, add the GitHub secret and uncomment the env line in `ci.yml`; nothing else changes.
- What 8.2 calls `users.otp_secret` is `totp_credentials.secret` since the Step 7 relocation — that's the column now encrypted (non-deterministic). The deterministic proof field is `notes.lookup_email` on the scratch model, standing in for Phase 1's `patients.email`.
- `login.succeeded` metadata records which second factor was used (`none`/`totp`/`recovery_code`). A failed *password* writes no audit row: there's no authenticated actor and no tenant to attribute it to (the audit table is tenant-owned and RLS'd).
- The admin 2FA-reset (deferred from Step 7) also terminates the target's sessions, forcing re-login + re-enrollment. It ships route + controller + specs only; the staff user list UI arrives with Phase 1.

---

## Phase 0 exit checklist

- [ ] CI green on every push, tests running against real Postgres **as the runtime role**
- [ ] `bin/kamal deploy` is boring; TLS valid on apex + `app.`; wildcard-TLS TODO recorded for Phase 2
- [ ] Two seeded tenants; subdomains resolve; unknown subdomain 404s
- [ ] `require_tenant` raises on unscoped queries; jobs use `TenantScopedJob`
- [ ] Two DB roles; `FORCE ROW LEVEL SECURITY` + fail-closed policies via the migration helper
- [ ] All eight boundary-crossing tests pass — and fail when protections are deliberately broken
- [ ] Staff login = password + TOTP; recovery codes single-use; admin resets audited
- [ ] `Audit.record` pattern live and DB-append-only; encryption seam proven with both modes
- [ ] No secrets anywhere in Git history

When every box is checked, Phase 0 is complete and Phase 1 (scheduling MVP — see `scheduling-saas-plan.md` §6/§7) begins on a foundation that is deployed, continuously verified, and safe to build fast on.
