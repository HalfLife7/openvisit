# Phase 1 — Implementation Guide

Detailed, step-by-step instructions for executing `phase-1-build-order.md` (which carries the *why* and the ordering rationale; this document carries the *how*). The domain spec is `scheduling-saas-plan.md` §6; the security conventions are §5. Written to be used **with an AI coding assistant working in the project folder** — each step states its goal, exact actions, verification, and a "Done when" gate.

Unlike the Phase 0 guide, this one was written up front (2026-07-09), before any Phase 1 step started. Expect reality to deviate in small ways: when it does, follow the repo `CLAUDE.md` rule — **stop and report the conflict, don't improvise** — and record the resolution in a "Step N decisions" subsection here, exactly as Phase 0 did.

**Entry gate:** Phase 0 exit checklist fully checked; the Phase 1 build-order PR merged. Do not start Step 1 from an unmerged docs branch.

---

## Instructions for the AI assistant (read first)

You are building **Phase 1 (scheduling MVP) of a multi-tenant healthcare scheduling SaaS** (Rails 8, PostgreSQL, Hotwire, RSpec). Phase 0 made tenant isolation provably correct; your job is to build the scheduling core **on top of those patterns without ever stepping around them**. Rules, in addition to everything in the repo `CLAUDE.md`:

1. **One step per session, one branch + one PR per step.** Branch `step/N-short-slug` from up-to-date `main`; PR title `Phase 1 Step N — <step name>`; draft PR early so CI runs; the developer merges. Never commit to `main`.
2. **Every new tenant-owned table goes through `add_tenant_scoping`** (`lib/migration_helpers/tenant_scoped.rb`) — never hand-written `tenant_id` or RLS. The meta-specs in `spec/isolation/database_environment_spec.rb` pick new tables up automatically; the exemption list stays exactly `%w[users]`.
3. **Every new tenant-owned table also gets the shared isolation example** (`it_behaves_like "a tenant-isolated table"`, built in Step 1) in `spec/isolation/`.
4. **Every controller action that reads or writes patient data calls `Audit.record`** — including *reads* (accounting-of-access). Added as the feature is built, never retrofitted. Metadata carries ids and event facts only, **never PHI**.
5. **Every migration adding a PHI field also updates `config.filter_parameters`** (`config/initializers/filter_parameter_logging.rb`). Log IDs, never attributes; never `.inspect` a model with encrypted fields.
6. **Encrypted fields flow through the `KeySource` seam** (`config/initializers/encryption.rb`) — you never touch key material; `encrypts` just works. Deterministic mode **only** for fields that must be queried with `where`.
7. **Migrations run as the owner via `bin/migrate`; the app and specs connect as `openvisit_runtime`.** After anything that rebuilds the test DB, use `bin/prepare_test` (plain `db:test:prepare` drops the runtime role's grants). Run the suite with `bin/rspec`.
8. **Run the full suite after every change; never proceed on a red suite; never weaken a spec** — especially `spec/isolation/`. A failing isolation spec means the implementation is wrong.
9. **Timezone discipline:** all timestamps are `timestamptz` (UTC instants). The location's IANA timezone (Step 1) is used **only at the edges** — parsing user-entered wall-clock times and rendering. Never `Time.parse` server-side without a zone; never assume a day is 24 hours.
10. **When uncertain about isolation, encryption, auth, audit, or deploys: ask the developer.** Everywhere else, prefer the most conventional Rails approach.

**Existing plumbing you must reuse, not reinvent:**

| Concern | Where it lives |
|---|---|
| Tenant scoping in migrations | `add_tenant_scoping` in `lib/migration_helpers/tenant_scoped.rb` |
| Both tenant layers in requests | `with_tenant` / `with_tenant_transaction` in `ApplicationController` |
| Staff surface (auth, tenant from user) | `Staff::BaseController` + `Authentication` concern |
| Public tenant surface | `PublicController` + `TenantResolvable` |
| Jobs | `TenantScopedJob` (first arg = tenant_id) |
| Audit writes | `Audit.record(actor:, action:, subject:, metadata:)` |
| Encryption keys | `KeySource` — just declare `encrypts` |
| Test tenant plumbing | `as_tenant` / `with_rls_tenant` in `spec/support/tenant_rls_helpers.rb` |
| Test data | FactoryBot, tenant always explicit — a factory must never invent a tenant |

---

## Decision record (settled 2026-07-09, before Step 1 — do not re-litigate)

The build-order's pre-step decision round, resolved with the developer:

1. **Appointment lifecycle statuses (Steps 4–5):** `booked → arrived → completed`, plus terminal `cancelled` and `no_show`. **No `confirmed` in Phase 1** — confirmation is patient-driven and only becomes real when reminders exist (Phase 3); it will be a trivial addition to the string-backed enum then. **Only `cancelled` frees the reservation** — the exclusion constraint's predicate is exactly `status <> 'cancelled'` as designed in plan §6. `no_show` and `completed` keep their reservations (the times are in the past; freeing is moot and history stays consistent).
2. **Staff idle-session timeout (Step 8):** **30 minutes idle + 12 hours absolute.** Idle window rarely fires during active front-desk work; the absolute cap guarantees no session outlives a working day.
3. **Staff invite flow (Step 1):** **one-time invitation link.** No email until Phase 2 (SES), so the admin creates the user and the app displays a signed, expiring invitation URL once; the admin conveys it. The link lets the new staff member set a password; normal login then corrals them into TOTP enrollment. In Phase 2 the same link gets emailed instead of displayed — no rework.
4. **Staging environment:** **deferred to Phase 2 entry** (second Kamal destination on the droplet). It matters once a public surface exists; recorded as a committed Phase 2-entry task in Step 8 so it can't silently slip.

### Guide-level design decisions (made writing this document — flag disagreement before the affected step)

- **Patient search (Step 2)** is deterministic-email exact match plus **in-memory filtering over the tenant's decrypted roster** for names. Non-deterministic ciphertext can't be `LIKE`-searched — that's the point of it — and a single clinic's roster (hundreds to low thousands) decrypts fast enough. This is a deliberate scale ceiling with a recorded upgrade path (blind index) if a tenant's roster outgrows it.
- **`date_of_birth` is an encrypted string column** (ISO-8601), not a `date` — ActiveRecord Encryption only encrypts string/text columns.
- **Money is integer cents, CAD implicit** (`price_cents`). No money gem. Durations and buffers are integer minutes.
- **No denormalized `practitioner_id` on appointments** — the practitioner is reached through `reservation → resource → user`, and the calendar queries reservations anyway (plan §6 accepts the join-heavier shape deliberately).
- **Reservation `status` includes `held` from day one** (dormant until Phase 4 waitlist) and appointment `source` includes `online` (dormant until Phase 2) — both are free to carry and match the constraint predicate / plan text.
- **Read-audit granularity:** `patient.viewed` per record view; `patient.searched` with result count only (the query string itself can be PHI — never store it); `calendar.viewed` with date range + practitioner ids (a calendar shows many patients; per-patient rows for a glance at a week grid would be noise, not accounting).
- **"Practitioner" is not a role check.** The `role` enum (admin/practitioner/reception) is authorization vocabulary; **bookability = having a practitioner `Resource`** (Step 4). A clinic owner with role `admin` can be bookable. The UI offers admin + practitioner users as bookable candidates; nothing in the schema forbids others.

---

## Step 1 — Locations and staff roles

**Goal:** `Location` (carries the timezone — the reference frame for everything downstream) and a minimal staff-management UI: list users, invite via one-time link, deactivate — giving the Phase 0 admin 2FA-reset (route + controller only, so far) its home. Roles already exist (`User#role` enum shipped in Phase 0 Step 7); this step makes them *do* something via a `require_admin` gate.

### 1.1 Branch

```bash
git checkout main && git pull
git checkout -b step/1-locations-and-staff-roles
```

### 1.2 Location model

```bash
bin/rails generate model Location name:string time_zone:string
```

Edit the generated migration into this shape (tenant scoping via the helper — the pattern every Phase 1 table follows):

```ruby
class CreateLocations < ActiveRecord::Migration[8.0]
  include MigrationHelpers::TenantScoped

  def change
    create_table :locations do |t|
      t.string :name, null: false
      t.string :time_zone, null: false   # IANA identifier, e.g. "America/Toronto"
      t.timestamps
    end
    add_tenant_scoping :locations
  end
end
```

Model:

```ruby
class Location < ApplicationRecord
  acts_as_tenant(:tenant)

  validates :name, presence: true
  # IANA identifiers only ("America/Toronto"), never Rails-friendly names or
  # fixed offsets — DST math depends on the real zone database.
  validates :time_zone, inclusion: { in: TZInfo::Timezone.all_identifiers,
                                     message: "must be an IANA timezone identifier" }

  def tz = ActiveSupport::TimeZone[time_zone]
end
```

Run `bin/migrate`, then `bin/prepare_test`.

### 1.3 The shared isolation example (built here, used by every later step)

Phase 0's guide (§6.5) planned this for the second tenant-owned table — that's now. Create `spec/support/shared_examples/tenant_isolated_table.rb`:

```ruby
# The per-table boundary checklist every new tenant-owned table runs.
# Usage (in a spec under spec/isolation/):
#
#   it_behaves_like "a tenant-isolated table", table: :locations, model: Location do
#     let(:create_row) { ->(tenant) { as_tenant(tenant) { create(:location, tenant:) } } }
#   end
#
# create_row must build a valid row for the given tenant THROUGH the factory
# under both tenant layers — creating the data itself exercises the layers.
RSpec.shared_examples "a tenant-isolated table" do |table:, model:|
  include TenantRlsHelpers

  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  it "returns zero rows with no tenant setting (fail closed)" do
    create_row.call(clinic_a)
    count = ActiveRecord::Base.connection.select_value("SELECT COUNT(*) FROM #{table}")
    expect(count).to eq(0)
  end

  it "returns only the current tenant's rows under RLS" do
    create_row.call(clinic_a)
    create_row.call(clinic_b)
    with_rls_tenant(clinic_a) do
      ids = ActiveRecord::Base.connection.select_values("SELECT tenant_id FROM #{table}")
      expect(ids.uniq).to eq([ clinic_a.id ])
    end
  end

  it "rejects a write that moves a row to a foreign tenant (WITH CHECK)" do
    row = create_row.call(clinic_a)
    with_rls_tenant(clinic_a) do
      expect {
        # requires_new: a rejected statement poisons the enclosing transaction
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute(
            "UPDATE #{table} SET tenant_id = #{clinic_b.id} WHERE id = #{row.id}"
          )
        end
      }.to raise_error(ActiveRecord::StatementInvalid, /row-level security|new row violates/)
    end
  end

  it "raises at the ORM layer with no tenant set (fail loud)" do
    expect { model.all.to_a }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
```

> The exact assertion phrasing above is a template — port the real assertions from `spec/isolation/tenant_boundary_spec.rb`, which already proves each of these behaviors against `notes`. The shared example is that spec **generalized**, and the fourth example in particular should mirror how the existing spec asserts fail-loud ORM behavior. Verify the shared example detects breakage the same way the original does before trusting it (see the gate).

Create `spec/isolation/location_isolation_spec.rb` applying it, plus a factory `spec/factories/locations.rb` following the `notes` factory's discipline (no silent tenant).

### 1.4 User deactivation

Users are ORM-scoped but deliberately un-RLS'd (the sanctioned exemption) — plain migration, **no** `add_tenant_scoping`:

```bash
bin/rails generate migration AddDeactivatedAtToUsers deactivated_at:timestamptz
```

Model: `scope :active, -> { where(deactivated_at: nil) }` and `def active? = deactivated_at.nil?`.

Enforcement in **two** places (both matter):

- `Staff::SessionsController#create`: after `authenticate_by`, treat a deactivated user as a failed login (same generic alert — don't leak account status).
- `Authentication#resume_session`: a resumed session whose user is deactivated is terminated and treated as unauthenticated. (Belt and suspenders — deactivation also destroys sessions, below, but a race or a bug must not leave a live session working.)

The user lookup in `resume_session` runs pre-tenant — `Session` is global and `user` is the exempt table, so `session.user` works; do **not** add tenant plumbing there.

### 1.5 Invitation via one-time link

On `User`:

```ruby
# Invalidated automatically when the password changes (salt rotates).
generates_token_for :invitation, expires_in: 7.days do
  password_salt&.last(10)
end
```

Invited users are created with an unusable random password: `SecureRandom.base58(32)`. Flow:

- `Staff::UsersController` (admin-only): `index`, `new`, `create` (email + role), `deactivate`/`reactivate` (member actions, or a single `update` toggling — prefer explicit member `POST` actions for auditability). After `create`, render/show the invitation URL **once**: `invitation_url(token: user.generate_token_for(:invitation))` — include a "regenerate link" action for when it expires unaccepted.
- `Staff::InvitationsController` with `allow_unauthenticated_access`, `skip_before_action :require_totp_enrollment`: `edit` (find by `User.find_by_token_for(:invitation, params[:token])` inside `ActsAsTenant.without_tenant` — a sanctioned pre-tenant site, same as login; 404 on bad/expired token), `update` (set password + confirmation, then redirect to login with a "sign in with your new password" notice). Do **not** auto-sign-in from the invitation — password login + TOTP enrollment is the one funnel.
- Deactivation destroys the target's sessions (`user.sessions.destroy_all`) so it takes effect immediately.

Routes go inside the existing `app.` subdomain constraint in `config/routes.rb` (`resources :users` with the member actions; `resources :invitations, param: :token, only: %i[edit update]`).

### 1.6 Authorization: `require_admin`

In `Staff::BaseController`:

```ruby
def require_admin
  redirect_to staff_root_path, alert: "Not authorized." unless Current.user.admin?
end
```

`before_action :require_admin` in `Staff::UsersController` and `Staff::LocationsController`. That's the entire Phase 1 authorization story — booking surfaces (Steps 6–7) are open to all staff roles; don't add a policy framework.

### 1.7 Staff-management UI + the 2FA-reset home

- `Staff::UsersController#index`: table of the tenant's users — email, role, TOTP enrolled?, active? — with per-row actions: deactivate/reactivate, **Reset 2FA** (submits to the existing `POST /users/:id/two_factor_reset` from Phase 0 Step 8 — it already terminates sessions and audits; this step only gives it a button), regenerate invite (if never accepted).
- `Staff::LocationsController` (admin-only): `index`, `new/create`, `edit/update`. No destroy — locations get referenced by appointments; removal is a later problem.
- Keep views in the plain style of the existing `app/views/staff/*` — no CSS framework detours.

### 1.8 Audit events

These are staff-account and access-control events (same family as the Phase 0 auth events — auditable actions even though not patient data): `user.invited` (metadata: `role`, `invited_user_id`), `user.invitation_accepted` (actor = the accepting user, wrapped in `with_tenant(user.tenant)` like the login events), `user.deactivated`, `user.reactivated` (metadata: `target_user_id`). Follow `Staff::SessionsController` / the two-factor reset controller for the established wrapping pattern.

### 1.9 Seeds

One location per tenant, idempotent:

```ruby
Tenant.find_each do |tenant|
  ActsAsTenant.with_tenant(tenant) do
    Location.find_or_create_by!(name: "Main Clinic") { |l| l.time_zone = "America/Toronto" }
  end
end
```

(Seeds run as the owner role with `require_tenant` satisfied by `with_tenant` — same as the existing user seeds. Give clinic-b a different zone, e.g. `America/Vancouver`, so timezone bugs have a chance to show in dev.)

### Specs to write

- `spec/models/location_spec.rb` — timezone validation accepts `America/Toronto`, rejects `EST`, `Eastern Time (US & Canada)`, garbage.
- `spec/isolation/location_isolation_spec.rb` — shared example.
- `spec/requests/staff_users_spec.rb` — admin can list/invite/deactivate/reactivate; **practitioner and reception get redirected** by `require_admin`; deactivated user can't log in (generic error) and their live session dies; invitation token: sets password once, expired token 404s, token invalid after password set (salt rotation), accepted user is corralled into TOTP enrollment on first login.
- `spec/requests/staff_locations_spec.rb` — admin CRUD, non-admin blocked.
- Audit assertions for each event, following `spec/requests/audit_trail_spec.rb` patterns.
- Cross-tenant: clinic A admin's user list never contains clinic B users (this falls out of ORM scoping — assert it anyway at the request level).

### Gotchas

- `users` gets **no** RLS — do not "fix" that; it's the sanctioned exemption. The meta-spec's exemption list stays `%w[users]`.
- Deactivation UI must not let an admin deactivate **themselves** (guard + spec) — a tenant with zero active admins is bricked.
- Request specs that switch hosts mid-test: use path strings (`get "/users"`) with `host!`, not memoized url helpers (Phase 0 Step 3 gotcha).
- The invitation `edit/update` actions run pre-tenant on the `app.` surface — model them on `Staff::PasswordsController`, which solves the identical problem.

**Done when:** full suite green via `bin/rspec` (including the new shared-example spec proving `locations` isolated); deliberately commenting out `add_tenant_scoping :locations` in a scratch migration on a scratch branch makes the meta-spec fail (drill — do not commit); in dev: admin invites a user at `app.lvh.me:3000`, copies the link, opens it in a private window, sets a password, logs in, gets corralled into TOTP enrollment; a deactivated user's session dies immediately; the 2FA-reset button works end-to-end; CI green on the PR.

### Step 1 decisions (recorded during implementation, 2026-07-10)

- **§1.4's "session.user works" was wrong on mechanics:** a bare `session.user` pre-tenant raises `ActsAsTenant::Errors::NoTenantSet` (verified empirically — acts_as_tenant scopes the association load like any User query). The deactivation check in `resume_session` wraps the read in `ActsAsTenant.without_tenant`, the same sanctioned-site pattern as every other pre-tenant users read. The intent of "no tenant plumbing" (don't resolve/set a tenant during resumption) is preserved.
- **`users` gained `invited_at` + `invitation_accepted_at`** (not in the guide's schema). "Regenerate invite (if never accepted)" needs a server-side gate, not just UI: a regenerated invitation token for an account that already set its password is a sign-in link for a live user — an admin-to-account-takeover surface. `invitation_pending?` (`invited_at` set, `invitation_accepted_at` nil) is that gate, and only invite-created users ever qualify.
- **The `role` enum is now `validate: true`:** a crafted role in the invite form is a validation error instead of an `ArgumentError` 500. No behavior change for valid values.
- **The §1.9 seed snippet was insufficient:** `locations` is RLS'd with FORCE, so even the owner needs `app.current_tenant` set — `ActsAsTenant.with_tenant` alone satisfies only the ORM layer and the INSERT is rejected. The seed sets both layers (transaction + `set_config`, the `ApplicationController#with_tenant` shape).
- **Invitation URL helper is `edit_invitation_url(token:)`** — with `only: %i[edit update]` there is no `invitation_url` show route; §1.5's snippet was shorthand.
- **Timezone validation uses `TZInfo::Timezone.all_country_zone_identifiers`, not `all_identifiers`** (§1.2's snippet). The full identifier list legitimately contains legacy fixed-offset zones — `"EST"` is a real IANA identifier — and its contents vary by platform (Debian moved legacy zones to tzdata-legacy; Ubuntu ships them inline), which CI caught as a dev-green/CI-red split on the "rejects EST" spec. Country zones (zone1970.tab) are platform-stable and match the intent: a clinic is a real place in a country.
- **Blank password on acceptance is refused explicitly:** `has_secure_password` ignores a blank password on update, so without the guard a blank submission would mark the invitation accepted while leaving the random unusable password in place, stranding the account.

### Step 1 review fixes (PR #8 review, 2026-07-10)

- **Regenerating an invitation now revokes the old link first:** the token derives from the password salt, so the old link previously stayed valid until its own 7-day expiry — but regeneration exists precisely for a link that may be in the wrong hands. The action rotates the (still unusable) placeholder password before minting, which kills every prior token.
- **The TOTP second step re-checks `active?`:** deactivation was enforced at the password step and at resumption but not between them — a user deactivated mid-login could complete the challenge, briefly creating a session and recording a misleading `login.succeeded`. `pending_user` now returns nil for a deactivated account.
- **Deactivation closes the invitation path too:** a deactivated invitee's link 404s like any bad token, and regenerating an invitation for a deactivated account is refused (reactivate first) — previously the invitee could set a password only to hit the generic sign-in refusal with no explanation.
- **Invitation acceptance surfaces real errors and audits atomically:** the flash said "Passwords did not match" for every failure (including blank and >72 bytes — safe to be specific, the caller holds a valid token); and because this action runs pre-tenant (outside the around_action that makes admin actions atomic), the password update and the `user.invitation_accepted` audit fact committed separately — both now commit in one `with_tenant` transaction.
- **Audit metadata carries no ids the subject columns already hold:** `invited_user_id`/`target_user_id` duplicated `subject_id` and were dropped before entries accumulated in the append-only log; `role` stays — it captures the role at invite time. Note for later steps: the admin actions are already state-change+audit atomic via `with_tenant_transaction`; only pre-tenant actions need their own wrapping.
- **New-location timezone select defaults to America/Toronto** (developer decision) — previously the alphabetical first, Africa/Abidjan; a silently wrong zone is the DST bug class Location exists to prevent.
- **Token-in-URL-path is accepted as-is** (developer decision): same shape as Rails' own password reset; single-use, salt-revoked, 7-day-bounded. Revisit only if log-hygiene requirements tighten.

---

## Step 2 — Patients: the first real PHI table

**Goal:** `Patient` with encrypted PHI, per-tenant search, read-auditing on views, soft delete — the step where every Phase 0 pattern meets real data. Ends by **retiring the `Note` scratch model**, whose `lookup_email` was explicitly the stand-in for `patients.email`.

### 2.1 Branch: `step/2-patients`

### 2.2 Migration

```ruby
class CreatePatients < ActiveRecord::Migration[8.0]
  include MigrationHelpers::TenantScoped

  def change
    create_table :patients do |t|
      # All PHI columns are string/text — ActiveRecord Encryption requires it.
      t.string :first_name, null: false
      t.string :last_name,  null: false
      t.string :date_of_birth            # ISO-8601 string, encrypted
      t.string :email                    # deterministic — the ONE lookup field
      t.string :phone
      t.text   :address
      t.string :health_card_number
      t.timestamptz :deleted_at          # soft delete from day one
      t.timestamps
    end
    add_tenant_scoping :patients
  end
end
```

**Same commit** extends `config/initializers/filter_parameter_logging.rb`:

```ruby
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :name, :birth, :phone, :address, :health_card   # PHI (Phase 1 Step 2) — substring-matched
]
```

(`:name` catches `first_name`/`last_name`; `:birth` catches `date_of_birth`. `:email` was already present.)

### 2.3 Model

```ruby
class Patient < ApplicationRecord
  acts_as_tenant(:tenant)

  # Deterministic ONLY here — email is the lookup field (plan §5).
  encrypts :email, deterministic: true
  encrypts :first_name, :last_name, :date_of_birth, :phone, :address, :health_card_number

  normalizes :email, with: ->(e) { e.strip.downcase.presence }

  validates :first_name, :last_name, presence: true
  validates :date_of_birth, format: { with: /\A\d{4}-\d{2}-\d{2}\z/, message: "must be YYYY-MM-DD" },
                            allow_nil: true

  scope :active,  -> { where(deleted_at: nil) }
  scope :deleted, -> { where.not(deleted_at: nil) }

  def full_name = "#{first_name} #{last_name}"
  def date_of_birth_as_date = date_of_birth&.then { Date.iso8601(_1) }
  def soft_delete! = update!(deleted_at: Time.current)
  def restore!     = update!(deleted_at: nil)
end
```

No `default_scope` — soft-deleted rows stay reachable on purpose (restore, audits); controllers use `.active` explicitly.

### 2.4 Search — decide-once, documented ceiling

`Patient.search(q)` (class method), used by the controller and later by Step 7's picker:

```ruby
# Encrypted-at-rest name fields cannot be LIKE-searched — that is the point
# of non-deterministic encryption. Strategy (guide decision, Step 2):
#   1. If q looks like an email: exact match via the deterministic column (fast, indexed-able).
#   2. Otherwise: decrypt-and-filter the tenant's active roster in memory.
# Ceiling: fine for clinic-sized rosters (low thousands). If a tenant outgrows
# it, the upgrade is a blind index (keyed HMAC of normalized name) — do NOT
# weaken encryption to make SQL search work.
def self.search(q)
  q = q.to_s.strip.downcase
  return none if q.blank?
  if q.match?(URI::MailTo::EMAIL_REGEXP)
    active.where(email: q)
  else
    active.select { |p| p.full_name.downcase.include?(q) }
          .sort_by { |p| [ p.last_name.downcase, p.first_name.downcase ] }
  end
end
```

Note the return type is an array in the name branch — the controller treats both uniformly (`.first(50)` cap). Sorting also happens in memory for the same reason searching does.

### 2.5 Controller + views

`Staff::PatientsController` (all staff roles — reception manages the roster): `index` (roster + `?q=` search), `show`, `new/create`, `edit/update`, `destroy` (soft delete), `restore` (member `POST`, admin-only). Views: plain forms; `date_of_birth` as `<input type="date">` (submits ISO-8601, matching the validation).

### 2.6 Audit — read-auditing becomes real here

| Action | Event | Metadata |
|---|---|---|
| `show` | `patient.viewed` | — (subject: the patient) |
| `index` with `q` | `patient.searched` | `{ result_count: n }` — **never the query string** (a name is PHI) |
| `create` | `patient.created` | — |
| `update` | `patient.updated` | `{ changed: patient.previous_changes.keys - %w[updated_at] }` — field **names**, never values |
| `destroy` | `patient.soft_deleted` | — |
| `restore` | `patient.restored` | — |

All with `actor: Current.user`, `subject: patient`. The plain `index` (no query) is a roster browse — audit as `patient.searched` with `{ result_count: }` too, so every listing of patient names leaves a trace.

### 2.7 Retire the scratch model (last commits of the step, in order)

The `Note` model currently anchors the isolation suite and the encryption proof. Replace, then drop:

1. Add `spec/isolation/patient_isolation_spec.rb` (shared example) and rewrite `spec/models/encryption_spec.rb` against `Patient`: a raw `SELECT` of each encrypted column does **not** contain the plaintext, the model round-trips, `where(email:)` finds via the deterministic column, and two rows with equal plaintext in a non-deterministic field have **different** ciphertexts.
2. Rewrite the notes-based specs: `spec/isolation/tenant_boundary_spec.rb` and `spec/isolation/job_isolation_spec.rb` swap `Note`/`create_note!` for `Patient`/`create_patient!` (rename the helper in `spec/support/tenant_rls_helpers.rb`); `spec/isolation/request_isolation_spec.rb`'s tenant-data surface moves from the public home page to the **staff patients index** (sign in as clinic-A staff, assert clinic-B patient names never appear — reuse the sign-in helpers from `spec/requests/staff_authentication_spec.rb`).
3. Revert the public home view to tenant name only (it currently renders notes as the request-level isolation surface).
4. Drop: migration `drop_table :notes`, delete `app/models/note.rb`, `spec/factories/notes.rb`, `spec/fixtures/notes.yml`, any lingering references (`git grep -i note` — expect hits only in docs and this guide).
5. Full suite + breakage sanity: the meta-spec's "exemption list honest" check still passes (notes was never exempt), and `patients` now appears in every table-sweeping meta-spec run.

### Gotchas

- **Never log or `.inspect` a Patient.** Exception messages and `logger.debug` are the leak paths `filter_parameters` doesn't cover.
- Deterministic `where(email:)` only works with the **normalized** value — always query through the model (normalization applies) or normalize first.
- Factories: `spec/factories/patients.rb` must not invent a tenant (Phase 0 §6.0 discipline); give it sequence-based names/emails.
- `ORDER BY last_name` in SQL orders by **ciphertext** — meaningless. Any ordering of encrypted fields is in-memory (2.4 already does this).
- The request-isolation rewrite (2.7) is the riskiest edit of the step: it must still *fail* if isolation breaks. After the rewrite, re-run one Phase 0 breakage drill (`ALTER TABLE patients DISABLE ROW LEVEL SECURITY` in a psql session against the test DB → the RLS specs must go red → restore with `bin/prepare_test`).

**Done when:** suite green; in `psql` (as owner) `SELECT first_name, email FROM patients LIMIT 1` shows ciphertext for both; dev walkthrough — create/search/view/edit/soft-delete/restore a patient at `app.lvh.me:3000` and `SELECT action, subject_id, metadata FROM audit_entries` shows the corresponding events with no PHI in metadata; the breakage drill above detected; `notes` gone from `structure.sql`; CI green.

---

## Step 3 — Services, practitioner overrides, and booking-rule columns

**Goal:** `Service` (defaults: duration/buffer/price + `online_bookable`), `PractitionerService` (nullable overrides), booking-rule columns layered tenant → service with a most-specific-wins resolver. The booking-rule columns and `online_bookable` are **dormant until Phase 2** — land them, resolve them, test the resolver, build no UI around them beyond the service form fields.

### 3.1 Branch: `step/3-services-and-overrides`

### 3.2 Migrations (three, in this order)

**Tenant defaults — non-null with sane clinic defaults** (dormant until Phase 2, so defaults are cheap to change later):

```ruby
class AddBookingRuleDefaultsToTenants < ActiveRecord::Migration[8.0]
  def change
    add_column :tenants, :min_lead_time_minutes,     :integer, null: false, default: 120
    add_column :tenants, :booking_horizon_days,      :integer, null: false, default: 90
    add_column :tenants, :cancellation_window_hours, :integer, null: false, default: 24
    add_column :tenants, :slot_granularity_minutes,  :integer, null: false, default: 15
  end
end
```

**Services** (tenant-scoped):

```ruby
create_table :services do |t|
  t.string  :name, null: false
  t.integer :duration_minutes, null: false
  t.integer :buffer_minutes,   null: false, default: 0
  t.integer :price_cents,      null: false
  t.boolean :online_bookable,  null: false, default: false   # dormant until Phase 2
  # Booking-rule overrides — nullable = inherit the tenant default.
  t.integer :min_lead_time_minutes
  t.integer :booking_horizon_days
  t.integer :cancellation_window_hours
  t.integer :slot_granularity_minutes
  t.timestamptz :deleted_at    # retire services without breaking booked history
  t.timestamps
end
add_tenant_scoping :services
```

**PractitionerServices** (tenant-scoped): `user` reference (null: false), `service` reference (null: false), nullable `duration_minutes` + `price_cents`, `add_index :practitioner_services, [:user_id, :service_id], unique: true`.

### 3.3 Models

```ruby
class Service < ApplicationRecord
  acts_as_tenant(:tenant)
  has_many :practitioner_services, dependent: :destroy

  validates :name, presence: true
  validates :duration_minutes, :price_cents, numericality: { greater_than: 0 }
  validates :buffer_minutes, numericality: { greater_than_or_equal_to: 0 }

  scope :active, -> { where(deleted_at: nil) }

  # Most-specific-wins (plan §6): service override, else tenant default.
  # Never returns nil — tenant columns are non-null.
  BOOKING_RULES = %i[min_lead_time_minutes booking_horizon_days
                     cancellation_window_hours slot_granularity_minutes].freeze
  BOOKING_RULES.each do |rule|
    define_method(:"effective_#{rule}") { self[rule] || tenant[rule] }
  end

  # Per-practitioner resolution — the ONE lookup Step 5 snapshots from.
  def duration_minutes_for(user)  = override_for(user)&.duration_minutes || duration_minutes
  def price_cents_for(user)       = override_for(user)&.price_cents      || price_cents

  private

  def override_for(user) = practitioner_services.find_by(user:)
end
```

`PractitionerService`: `acts_as_tenant(:tenant)`, `belongs_to :user`, `belongs_to :service`, uniqueness validation on `user_id` scoped to `service_id`, nullable numericality (`allow_nil: true, greater_than: 0`) on both overrides. A row with both overrides nil is legal-but-pointless; don't forbid it.

**Note on `tenant[rule]`:** inside a request `ActsAsTenant.current_tenant` is set and `service.tenant` is readable (the `tenants` table has no RLS — it's the boundary, not data crossing it). No special plumbing needed.

### 3.4 UI (admin-only)

- `Staff::ServicesController`: `index` (active services: name, duration, buffer, price), `new/create`, `edit/update`, `destroy` → soft delete (guard: warn-only in Phase 1; once appointments exist they snapshot, so retiring a service never corrupts history). The form exposes name/duration/buffer/price + a collapsed "Advanced (online booking — not yet active)" section with `online_bookable` and the four override fields, each labeled "blank = clinic default (X)".
- Overrides UI on the service **show** page: a table of bookable-candidate users (role admin or practitioner) with their effective duration/price and an inline form per row → `Staff::PractitionerServicesController` (`create`, `update`, `destroy` — destroy = "revert to service default"). Keep it request/HTML-simple; no Stimulus needed.

Services are not patient data — **no `Audit.record` here** (the convention covers patient data; say so in a code comment so a future step doesn't cargo-cult audit calls onto everything).

### Specs to write

- `spec/isolation/service_isolation_spec.rb`, `spec/isolation/practitioner_service_isolation_spec.rb` — shared example (the practitioner_services `create_row` builds its user + service under the same tenant, explicitly).
- `spec/models/service_spec.rb` — resolver: service override wins; null falls through to tenant default; `effective_*` never nil; `duration_minutes_for`/`price_cents_for` with an override row, with a row whose fields are nil (falls through), and with no row.
- Request specs: admin CRUD; non-admin blocked; override create/update/destroy round-trip.
- Cross-tenant: an override row can't reference another tenant's service/user — falls out of RLS + ORM scoping, but assert the validation path doesn't leak existence (404, not 422).

### Gotchas

- `price_cents` in forms: expose a `price_dollars` virtual attribute or accept cents directly — pick **cents directly** with a labeled field ("in cents") for Phase 1; a currency-formatting detour is not this step.
- The unique index on `[user_id, service_id]` is global, not per-tenant — fine, since both FKs are already tenant-bound by RLS, and simpler than a three-column index.
- Don't validate "user must have practitioner role" on `PractitionerService` — bookability is Resource-based (Step 4) and the clinic owner is an admin (see decision record).

**Done when:** suite green; resolver specs prove all three fallthrough layers; dev walkthrough — create a service, set one practitioner override, see effective values render; `\d services` shows RLS + policy; CI green.

---

## Step 4 — Resources, reservations, and the exclusion constraint

**Goal:** `btree_gist`, `Resource` (practitioner-backed), `Reservation`, and the exclusion constraint — then **attack it**: overlap, touching ranges, cancelled rows, cross-resource, UPDATE moves, and true concurrent inserts. No appointments yet; the guarantee is proven bare, exactly as RLS was.

### 4.1 Branch: `step/4-reservations-exclusion-constraint`

### 4.2 Migrations

**Extension** (owner-only DDL — `bin/migrate` handles it): `enable_extension "btree_gist"` — verify it lands in `structure.sql`.

**Resources** (tenant-scoped):

```ruby
create_table :resources do |t|
  t.string :kind, null: false                                # "practitioner" (rooms/equipment later, no schema change)
  t.references :user, foreign_key: true                      # set when kind = practitioner
  t.references :location, foreign_key: true                  # for rooms/equipment later; nullable now
  t.timestamptz :deactivated_at
  t.timestamps
end
add_tenant_scoping :resources
add_index :resources, :user_id, unique: true, where: "user_id IS NOT NULL"
```

**Reservations** (tenant-scoped; `appointment_id` arrives in Step 5 — appointments don't exist yet, and that's the point):

```ruby
create_table :reservations do |t|
  t.references :resource, null: false, foreign_key: true
  t.timestamptz :starts_at, null: false
  t.timestamptz :ends_at,   null: false
  t.string :status, null: false, default: "booked"           # booked | held | cancelled
  t.timestamptz :expires_at                                  # for held (Phase 4 waitlist), dormant
  t.timestamps
end
add_tenant_scoping :reservations
add_check_constraint :reservations, "ends_at > starts_at", name: "reservation_range_valid"
add_check_constraint :reservations, "status IN ('booked','held','cancelled')", name: "reservation_status_valid"
```

**The constraint itself** (separate migration so its meaning is one reviewable diff):

```ruby
class AddNoOverlapConstraintToReservations < ActiveRecord::Migration[8.0]
  def up
    execute <<~SQL
      ALTER TABLE reservations
        ADD CONSTRAINT no_overlapping_reservations
        EXCLUDE USING gist (
          resource_id WITH =,
          tstzrange(starts_at, ends_at) WITH &&
        )
        WHERE (status <> 'cancelled');
    SQL
  end

  def down
    execute "ALTER TABLE reservations DROP CONSTRAINT no_overlapping_reservations;"
  end
end
```

Semantics to verify by test, not by faith:

- `tstzrange` default bounds are `[)` — **half-open**, so back-to-back reservations (A ends 10:00, B starts 10:00) do **not** conflict. This is required for adjacent bookings and must have an explicit spec.
- `held` blocks (predicate excludes only `cancelled`) — the Phase 4 waitlist-hold design depends on it; spec it now while it's three lines.
- The constraint fires on UPDATE too (moving a reservation onto another one), but a row never conflicts with **itself** — rescheduling in place is safe.

### 4.3 Models

```ruby
class Resource < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :user, optional: true
  has_many :reservations

  enum :kind, %w[practitioner].index_by(&:itself)   # rooms/equipment later
  validates :user, presence: true, if: :practitioner?
  scope :active, -> { where(deactivated_at: nil) }
end

class Reservation < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :resource

  enum :status, %w[booked held cancelled].index_by(&:itself)
  # INVARIANT (plan §6): reservations are DERIVED from appointments, never
  # edited directly. The code-level guard lands with Appointment in Step 5;
  # until then this model has no write API beyond specs.
end
```

### 4.4 Making practitioners bookable

Add a "Bookable" toggle to the Step 1 staff-management UI (admin-only): creates `Resource.create!(kind: "practitioner", user:)` or sets/clears `deactivated_at`. Seeds: make each tenant's admin bookable, and add one seeded practitioner-role user per tenant (invite flow can't run in seeds — create directly, enrolled state doesn't matter for seeds) with a resource.

### 4.5 The adversarial suite — `spec/models/reservation_overlap_spec.rb`

Test data: build reservations through a spec helper (`create_reservation!(tenant, resource:, starts_at:, ends_at:, status: "booked")` in `TenantRlsHelpers`, next to `create_patient!`) — Step 5 will re-route this one helper through the sanctioned derivation path, and no other spec code needs to change.

Deterministic cases (normal transactional specs). Expect `ActiveRecord::StatementInvalid` whose `cause` is `PG::ExclusionViolation`; remember a rejected statement poisons the enclosing transaction — wrap each expected failure in `transaction(requires_new: true)` (Phase 0 gotcha, same mechanics):

1. Overlapping insert, same resource → rejected.
2. Identical range, same resource → rejected.
3. Contained range (10:15–10:30 inside 10:00–11:00) → rejected.
4. Touching ranges (ends 10:00 / starts 10:00) → **accepted** (half-open).
5. Overlap on a *different* resource (same tenant) → accepted.
6. Overlap with a `cancelled` reservation → accepted; flipping it back to `booked` while overlapped → **rejected** (UPDATE fires the constraint).
7. Overlap with a `held` reservation → rejected (holds block).
8. UPDATE moving reservation A onto reservation B's range → rejected; moving A onto A's own extended range → accepted (no self-conflict).

**The concurrency spec** (the one that proves "no race condition" is literal):

```ruby
RSpec.describe "reservation overlap under concurrency" do
  # Threads need their own DB connections; rows inside the test transaction
  # are invisible to them. So: no transactional wrapping, no fixtures —
  # this spec creates and deletes its own committed rows.
  self.use_transactional_tests = false

  it "admits exactly one of two concurrent overlapping inserts" do
    tenant = resource = nil
    ActiveRecord::Base.transaction do   # committed setup, as the runtime role under RLS
      # set_config + ActsAsTenant, then create tenant-owned rows via the helpers
    end

    results = Array.new(2) do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do |conn|
          conn.transaction do
            conn.exec_query("SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ])
            conn.execute(<<~SQL)
              INSERT INTO reservations (tenant_id, resource_id, starts_at, ends_at, status, created_at, updated_at)
              VALUES (#{tenant.id}, #{resource.id}, '2026-08-03 14:00Z', '2026-08-03 15:00Z', 'booked', now(), now())
            SQL
          end
          :ok
        rescue ActiveRecord::StatementInvalid => e
          raise unless e.cause.is_a?(PG::ExclusionViolation)
          :conflict
        end
      end
    end.map(&:value)

    expect(results.sort).to eq(%i[conflict ok])
  ensure
    # Committed data — clean up explicitly, in FK order (reservations → resource
    # → tenant …). Tenant-owned deletes need the same two tenant layers as the
    # setup did; the tenant row itself is unguarded.
  end
end
```

Fill in the setup/teardown concretely; the skeleton's load-bearing parts are: `use_transactional_tests = false`, per-thread connections, per-connection `set_config`, and asserting **exactly one** success. (Postgres blocks the second insert until the first commits, then raises — so this is deterministic, not flaky.) Keep this spec in the regular suite; it's fast.

Also add `spec/isolation/resource_isolation_spec.rb` + `reservation_isolation_spec.rb` (shared example) — note the reservation `create_row` needs a same-tenant resource chain, all explicit.

### Gotchas

- `bin/prepare_test` after the extension migration; if CI's Postgres image lacked `btree_gist` it would fail loudly — the standard `postgres:17` image has it; expect no CI change.
- The exclusion constraint checks **all** rows in the table regardless of RLS (constraints run as the table's internal machinery, not the querying role). That's fine — `resource_id WITH =` means only same-resource rows can ever collide, and resources are tenant-owned. Do not "add tenant_id to the constraint" — it would be redundant and muddy the semantics.
- In the concurrency spec, fixtures are unavailable (`use_transactional_tests false` + global fixtures don't mix safely) — the spec builds its own tenant; never reuse `clinic_a`.
- Times in specs: always UTC literals (`Time.utc(...)` / `'...Z'`); timezone rendering is Step 6's problem, not this table's.

**Done when:** all constraint specs green including concurrency; `\d reservations` in psql shows `no_overlapping_reservations` + both check constraints; a manual psql drill as owner (`BEGIN; INSERT overlapping; --> error; ROLLBACK`) behaves; drill: `ALTER TABLE reservations DROP CONSTRAINT no_overlapping_reservations` in a scratch test-DB session → overlap specs go red → `bin/prepare_test` restores; CI green.

---

## Step 5 — Appointments and line items

**Goal:** `Appointment` + `AppointmentLineItem` with snapshotted price/duration, and the **derivation**: create/reschedule/cancel an appointment ⇒ create/move/release its reservation, atomically, with constraint violations surfaced as a clean domain error. Model-level only — no UI (Steps 6–7 render it).

### 5.1 Branch: `step/5-appointments-and-line-items`

### 5.2 Migrations

**Appointments** (tenant-scoped):

```ruby
create_table :appointments do |t|
  t.references :patient,  null: false, foreign_key: true
  t.references :location, null: false, foreign_key: true
  t.timestamptz :starts_at, null: false     # service time only — buffer lives on the reservation
  t.timestamptz :ends_at,   null: false
  t.string :status, null: false, default: "booked"
  t.string :source, null: false, default: "staff"   # "online" dormant until Phase 2
  t.timestamps
end
add_tenant_scoping :appointments
add_check_constraint :appointments,
  "status IN ('booked','arrived','completed','cancelled','no_show')", name: "appointment_status_valid"
add_index :appointments, :starts_at
```

**Line items** (tenant-scoped): `appointment` ref null: false, `service` ref null: false (lineage — points at the service *row*, but never re-read for pricing), `duration_minutes` int null: false, `price_cents` int null: false, `position` int null: false default 0. Phase 1 books exactly one line item; the table shape already fits add-ons (Phase 4).

**Reservations get their appointment**: `add_reference :reservations, :appointment, null: false, foreign_key: true` — preceded in the same migration by `execute "DELETE FROM reservations"` with a comment: only Step 4's bare test rows ever existed; production has none (verify on the droplet before deploy: `SELECT COUNT(*) FROM reservations`).

### 5.3 The derivation guard — reservations are never edited directly

```ruby
class Reservation < ApplicationRecord
  # ... Step 4 content ...
  belongs_to :appointment

  class DirectWriteForbidden < StandardError; end

  # The ONLY sanctioned write path is Appointment's derivation code. This
  # guard makes the plan-§6 invariant executable: Appointment and Reservation
  # both carry times/status by necessity; without it that duplication drifts.
  thread_mattr_accessor :derivation_in_progress
  before_save    { raise DirectWriteForbidden unless self.class.derivation_in_progress }
  before_destroy { raise DirectWriteForbidden }   # reservations are cancelled, never deleted

  def self.derive
    previous = derivation_in_progress
    self.derivation_in_progress = true
    yield
  ensure
    self.derivation_in_progress = previous
  end
end
```

Update Step 4's `create_reservation!` helper to wrap its create in `Reservation.derive { }` — and (only for specs) build a stub appointment or extend the helper to create one; keep the constraint specs' semantics untouched.

### 5.4 Appointment model — lifecycle + booking + derivation

```ruby
class Appointment < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :patient
  belongs_to :location
  has_many :line_items, class_name: "AppointmentLineItem", dependent: :destroy
  has_many :reservations

  class Conflict < StandardError; end
  class InvalidTransition < StandardError; end

  enum :status, %w[booked arrived completed cancelled no_show].index_by(&:itself)
  enum :source, %w[staff online].index_by(&:itself)

  # Decision record: only `cancelled` frees the reservation. Terminal states
  # have no exits; `confirmed` arrives with Phase 3 reminders.
  TRANSITIONS = {
    "booked"  => %w[arrived completed cancelled no_show],
    "arrived" => %w[completed cancelled],
  }.freeze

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

  def reschedule!(new_starts_at)
    raise InvalidTransition, "cannot reschedule a #{status} appointment" unless %w[booked arrived].include?(status)
    duration = ends_at - starts_at
    buffer   = reservations.first.ends_at - ends_at
    transaction do
      update!(starts_at: new_starts_at, ends_at: new_starts_at + duration)
      Reservation.derive do
        reservations.first.update!(starts_at: new_starts_at, ends_at: new_starts_at + duration + buffer)
      end
    end
  rescue ActiveRecord::StatementInvalid => e
    raise Conflict, "time conflicts with an existing booking" if e.cause.is_a?(PG::ExclusionViolation)
    raise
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
```

Notes on the deliberate choices in that code (keep them):

- **Rescue sits outside the `transaction` block** — a `PG::ExclusionViolation` aborts the transaction; rescuing inside and continuing would hit "current transaction is aborted" errors.
- **Duration/buffer for reschedule are derived from the existing rows**, not re-read from the service — snapshot semantics apply to time as well as price.
- Rescheduling onto a range overlapping **itself** works (constraint ignores self on UPDATE) — spec it.
- Line-item validations: presence/positivity on the snapshot columns; `AppointmentLineItem` is `acts_as_tenant(:tenant)` like everything else.
- No `destroy` path for appointments anywhere — cancellation is the only removal, history is retained.

### 5.5 Specs to write (`spec/models/appointment_spec.rb` + isolation specs)

- **Snapshotting:** book, then change the service's price/duration and the practitioner override — line item unchanged; effective price honors an override at booking time.
- **Buffer:** service with 15-min buffer, book 10:00–11:00 → reservation 10:00–11:15; booking 11:00–12:00 same practitioner → `Conflict` (inside buffer); 11:15 → fine.
- **Derivation atomicity:** force a conflict (pre-existing overlapping reservation) → `book!` raises `Conflict` **and** no appointment/line-item rows persisted (the transaction rolled back). Same for `reschedule!` onto a conflict: times unchanged after the raise.
- **Cancel frees:** book, cancel, book the same slot again → succeeds; reservation row still exists with `status: "cancelled"`.
- **Lifecycle:** every allowed transition; every forbidden one raises (`completed → arrived`, `cancelled → booked`, `no_show → completed`…); `no_show`/`completed` do **not** free the slot (rebooking over them → `Conflict`).
- **Guard:** `Reservation.create!` / `update!` / `destroy` outside `derive` raise `DirectWriteForbidden`.
- Isolation shared example for `appointments` and `appointment_line_items` (the `create_row` chain is now deep — patient + service + user + resource + location, all same-tenant, all explicit; write a small `spec/support` builder if it gets unwieldy, but keep the no-silent-tenant rule absolute).

### Gotchas

- `thread_mattr_accessor` state must always be reset (the `ensure` in `derive`) — a leaked `true` would disable the guard suite-wide; add one spec asserting the flag is false after `derive` raises.
- `e.cause` can be nil for non-PG statement errors — the `is_a?` handles it; don't match on message text (localized/version-dependent).
- Do not validate overlap in Ruby "to give nicer errors before the DB check" — that's a TOCTOU hole pretending to be UX; the constraint **is** the check, `Conflict` is the interface (Step 7 renders it).
- Audit for these mutations lands in Steps 6–7 controllers (there's no actor at the model layer). This is deliberate, not an omission — record nothing from `book!`.

**Done when:** all Step 5 specs green plus the whole suite; console walkthrough in dev (as documented in the PR): book two appointments back-to-back (works), a third overlapping (clean `Conflict`), reschedule it into the gap, cancel one and rebook its slot; isolation meta-specs list `appointments` + `appointment_line_items` automatically; CI green.

---

## Step 6 — Staff calendar (read-only)

**Goal:** a server-rendered day/week calendar per practitioner, in the **location's timezone**, DST-correct, over matured seeds. Read-only: no booking UI yet.

### 6.1 Branch: `step/6-staff-calendar`

### 6.2 Controller + query

`Staff::CalendarController#show`, routed `get "calendar" => "calendar#show"` inside the staff scope. Params: `date` (ISO, default today-in-location-zone), `practitioner_id` (default: first bookable), `view` (`day`|`week`, default day).

```ruby
def show
  @location     = Location.first!                    # Phase 1: single-location UI; param arrives with multi-location UX later
  @practitioners = User.active.joins(:resource).merge(Resource.active)   # adjust to the actual association shape
  @practitioner = @practitioners.find(params[:practitioner_id] || @practitioners.first.id)
  zone  = @location.tz
  @date = params[:date] ? Date.iso8601(params[:date]) : Time.current.in_time_zone(zone).to_date
  range = @view == "week" ? week_range(@date, zone) : day_range(@date, zone)

  resource = Resource.active.find_by!(user: @practitioner)
  @reservations = resource.reservations
    .where.not(status: "cancelled")
    .where("starts_at < ? AND ends_at > ?", range.last, range.first)
    .includes(appointment: [ :patient, :line_items ])
    .order(:starts_at)

  Audit.record(actor: Current.user, action: "calendar.viewed",
               metadata: { date: @date.iso8601, view: @view, practitioner_id: @practitioner.id })
end

private

# A "day" is the location's civil day — 23h/24h/25h depending on DST. Always
# built via the zone, never date ± 24.hours.
def day_range(date, zone)
  start = zone.local(date.year, date.month, date.day)
  start...(start + 1.day)   # zone-aware arithmetic lands on next midnight, even across DST
end

def week_range(date, zone)
  monday = date.beginning_of_week
  day_range(monday, zone).first...day_range(monday + 6, zone).last
end
```

Add `has_one :resource` to `User` if Step 4 didn't already (resources have a unique `user_id`, so `has_one` is honest).

The calendar shows patient names ⇒ it reads patient data ⇒ the `calendar.viewed` audit call above is **mandatory**, this step, not later (metadata: ids and dates only, per the decision record).

### 6.3 View

Keep the rendering humble and testable:

- Day view: one column, a row per 15-minute slot from 07:00–21:00 **local**, appointment blocks positioned by local start time with patient name, service name (from the line item), and status badge. Week view: seven such columns, Monday-first.
- Render appointment (service-only) times; optionally show the buffer as a lighter tail using the reservation's `ends_at`. All displayed times via `t.in_time_zone(@location.tz)`.
- Cancelled appointments don't render (their reservations are excluded by the query). `no_show`/`completed` render with their badge.
- Plain ERB partials + CSS grid; a `turbo_frame` around the grid with prev/next-day links is welcome, Stimulus is not needed.

### 6.4 Seeds matured (both tenants)

Extend `db/seeds.rb` (idempotent, dev-only guard as with users): per tenant — 2 bookable practitioners, 3 services (one with a buffer, one with a practitioner override), ~8 patients, and two weeks of appointments around today **booked via `Appointment.book!`** inside `ActsAsTenant.with_tenant`, keyed idempotently (skip when an appointment for that patient+start exists). Include: a back-to-back pair, a cancelled appointment, a completed one, a no_show — the calendar should show a realistic day out of the box. Seed appointments **on the DST-transition dates** too (2026-03-08 and 2026-11-01 in America/Toronto) so the calendar can be eyeballed there.

### Specs to write (`spec/requests/staff_calendar_spec.rb`)

- Appointment at `2026-07-15 18:00Z` for a Toronto location renders at **14:00** local (EDT); the same UTC hour on `2026-01-15` renders at **13:00** (EST).
- **DST days:** the calendar for 2026-03-08 (23-hour day) and 2026-11-01 (25-hour day) includes appointments booked either side of the transition, each at the correct local label; a day-range boundary check — an appointment at `04:59Z` on the morning after fall-back belongs to the *previous* local day (2026-11-01 EST midnight is 05:00Z) — assert the query window honors that.
- Week view spans exactly the local Monday-to-Sunday window.
- Cancelled appointments absent; completed/no_show present.
- `calendar.viewed` audit row per render, no PHI in metadata.
- Cross-tenant: clinic-A staff calendar never contains clinic-B patient names (extends the Step 2 request-isolation surface).
- Vancouver-zone tenant (clinic-b seed) renders the same UTC instant three hours earlier — one spec proving the zone comes from the **location**, not the server or a constant.

### Gotchas

- `Date.iso8601(params[:date])` raises on garbage — rescue to a 400/redirect, don't 500.
- `beginning_of_week` on a `Date` is zone-independent (dates are civil) — fine; it's *times* that need the zone.
- Never cache `Time.current.in_time_zone(zone).to_date` across a request boundary in tests — use `travel_to` for every date-sensitive spec.
- Seeds calling `Appointment.book!` will raise `Conflict` if re-run drifts — the idempotency key (skip-if-exists) must check before booking, not rescue after. Corollary (learned in review): every varying seed choice (patient, status parity) must be a pure function of the calendar date (e.g. `day.jd`), never of the day's position in the moving `today ± 7` window — position-derived choices drift on any later-dated re-run. `SEED_TODAY=<ISO date>` pins the window for the two-date re-seed drill.
- Known limitation (accepted for Step 6): appointments outside the 07:00–21:00 band clamp into the grid's edge rows, so a clamped block can visually stack on a real edge-of-day booking in the same cell. Labels stay truthful; only position is clamped. Revisit (off-hours strip or dynamic band) if out-of-hours bookings become a real workflow — same deferred status as buffer-tail rendering.

**Done when:** suite green including all DST specs; dev walkthrough — seeded calendar renders for both tenants' practitioners, day + week, prev/next navigation, and the 2026-03-08 / 2026-11-01 days look right by eye; audit rows accumulate on views; CI green.

---

## Step 6.5 — Migrate to Playwright (added 2026-07-18, after Step 6 shipped)

**Goal:** replace Selenium with Playwright as the system-spec browser driver via `capybara-playwright-driver` — **keeping Capybara, RSpec, and every existing spec unchanged**. This is a driver swap, not a test rewrite: the Capybara DSL stays, the `driven_by` hook stays, the subdomain/host conventions stay. Landed deliberately *before* Step 7, which writes the phase's real system-spec load — those specs should be born on the driver that will carry them.

**Why (developer decision, 2026-07-18):** Playwright's auto-waiting, event-driven protocol eliminates the classic Selenium flake classes (stale element, element-not-interactable); it is faster (WebSocket/CDP rather than Selenium's HTTP wire protocol); and its Trace Viewer records per-action before/after screenshots, DOM snapshots, and network activity for failed runs. Architectural bonus: Playwright launches its browser locally in the same container as the Rails app, so the dev container drops both the `selenium` sidecar **and** the `--host-resolver-rules` DNS workaround — `*.lvh.me → 127.0.0.1` becomes simply correct, and the dev-container path and CI path collapse into one driver configuration.

**Explicitly rejected:** a rewrite to Playwright Test (the Node runner). It would discard a green suite, split the test stack across two languages, and lose factories, transactional rollback, and `bin/rspec` as the single entry point. Not up for revisiting inside Phase 1.

**TDD note:** this step is the sanctioned exempt category — a pure infrastructure refactor under existing green specs. The two existing system specs (`spec/system/staff_login_spec.rb`, `spec/system/recovery_code_login_spec.rb`) *are* the test; the gate below adds a deliberate-failure drill instead of new specs.

### 6.5.1 Branch: `step/6.5-playwright-migration`

### 6.5.2 Gems

In `group :test`, replace `selenium-webdriver` with:

```ruby
# Playwright as the Capybara driver (pulls in playwright-ruby-client).
# The Node-side Playwright CLI + Chromium are installed by bin/setup_playwright
# at the exact version the Ruby client pins.
gem "capybara-playwright-driver"
```

`capybara` stays. Nothing outside `group :test` changes.

### 6.5.3 `bin/setup_playwright` — version-pinned browser install

The Ruby client only speaks to a matching Node-side Playwright; the pin is `Playwright::COMPATIBLE_PLAYWRIGHT_VERSION`. One script owns the install, used by both the devcontainer `postCreateCommand` and CI:

```bash
#!/usr/bin/env bash
# Installs the Playwright CLI + Chromium (with OS deps) at the exact version
# playwright-ruby-client is compatible with. Idempotent / rerunnable.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(bundle exec ruby -e 'require "playwright"; puts Playwright::COMPATIBLE_PLAYWRIGHT_VERSION')"
npx --yes "playwright@${version}" install chromium --with-deps
```

(`chmod +x`. The gem is `playwright-ruby-client`, the require is `playwright` — that's not a typo.)

### 6.5.4 Driver registration — `spec/support/capybara.rb` rewritten

The file keeps its name (it still configures Capybara; only the driver inside changes). The two-environment comment block goes away with the two environments:

```ruby
# System-spec driver: Playwright (via capybara-playwright-driver), replacing
# Selenium (Step 6.5). The browser runs locally in whatever environment runs
# the suite — dev container and CI are the same code path, and *.lvh.me's
# public 127.0.0.1 DNS is correct everywhere. Subdomains still matter:
# staff specs hit app.lvh.me, public specs hit clinic-*.lvh.me, mirroring
# production's *.openvisit.ca.
require "capybara/rspec"
require "capybara/playwright"

Capybara.server = :puma, { Silent: true }
Capybara.server_host = "0.0.0.0"
Capybara.server_port = ENV.fetch("CAPYBARA_SERVER_PORT", 45678).to_i
Capybara.default_max_wait_time = 5

Capybara.register_driver :openvisit_playwright do |app|
  Capybara::Playwright::Driver.new(
    app,
    # Same pin as bin/setup_playwright — an unpinned `npx playwright` could
    # resolve a different version than the Ruby client speaks.
    playwright_cli_executable_path: "npx playwright@#{Playwright::COMPATIBLE_PLAYWRIGHT_VERSION}",
    browser_type: :chromium,
    headless: true,
    viewport: { width: 1400, height: 1400 }
  )
end
```

`SystemUrlHelpers` and the `driven_by` before-hook stay exactly as they are — only the driver symbol changes (`:openvisit_chrome` → `:openvisit_playwright`). As with §1.3, the snippet is a template: verify the exact option names (`viewport` in particular) against the capybara-playwright-driver README at migration time. Note what did **not** carry over: `--no-sandbox` / `--disable-dev-shm-usage` are Selenium-era Chrome args; Playwright manages its own launch flags (Chromium sandbox is off by default) — do not re-add them wholesale.

### 6.5.5 Dev container — sidecar removed

- `.devcontainer/compose.yaml`: delete the `selenium` service and its `depends_on` entry.
- `.devcontainer/devcontainer.json`: remove `"SELENIUM_HOST": "selenium"` from `containerEnv`; add `"ghcr.io/devcontainers/features/node:1": {}` to `features` (the image has no Node — importmap app); `postCreateCommand` becomes `bin/setup --skip-server && bin/setup_playwright`.
- `CAPYBARA_SERVER_PORT` stays.

**The developer must rebuild the dev container after this lands** — say so prominently in the PR body.

### 6.5.6 CI — `system-test` job

The runner's implicit Chrome is no longer used; install Playwright's Chromium instead (runners have Node preinstalled), after "Set up Ruby" (the version constant needs the bundle):

```yaml
- name: Get Playwright version
  id: playwright-version
  run: echo "version=$(bundle exec ruby -e 'require "playwright"; puts Playwright::COMPATIBLE_PLAYWRIGHT_VERSION')" >> "$GITHUB_OUTPUT"

- name: Cache Playwright browsers
  uses: actions/cache@v4
  with:
    path: ~/.cache/ms-playwright
    key: playwright-${{ steps.playwright-version.outputs.version }}

- name: Install Playwright Chromium
  run: bin/setup_playwright
```

(The cache saves the browser download; `--with-deps`'s apt install still runs each time — acceptable, it's seconds.) The "Keep screenshots from failed system tests" step is untouched — rspec-rails' failure-screenshot hook goes through the driver's `save_screenshot`, which capybara-playwright-driver implements; the drill below proves it rather than trusting it.

### Gotchas

- **Version skew is the failure mode of this whole setup.** Every invocation path (`bin/setup_playwright`, `playwright_cli_executable_path`) pins `playwright@#{COMPATIBLE_PLAYWRIGHT_VERSION}`; an unpinned `npx playwright` that resolves newer dies at the protocol layer with confusing errors. When Dependabot later bumps `playwright-ruby-client`, the pin moves automatically everywhere — that's the point of deriving it from the constant.
- `Capybara.default_max_wait_time` still governs waiting (the driver honors it). One knob — don't additionally crank Playwright's own timeouts.
- Post-swap sweep: `git grep -i selenium` must return only docs/history; `git grep -n "openvisit_chrome"` must return nothing.
- Debug escape hatch, recorded not built: `page.driver.with_playwright_page { |pw_page| ... }` exposes the raw Playwright page (tracing, `pause`, etc.). Trace Viewer wiring is a later quality-of-life addition, not this step's scope.

**Done when:** full suite green via `bin/rspec` **and** `bin/rspec spec/system` inside the *rebuilt* dev container (no `SELENIUM_HOST` anywhere in the environment); deliberate-failure drill — temporarily break one system-spec assertion → the failure saves a screenshot under `tmp/screenshots` → revert (drill — do not commit); `docker ps` on the Mac shows no `openvisit-selenium-1` container after the rebuild; CI green on both jobs with the system job running Playwright's Chromium; PR body flags the required container rebuild.

---

## Step 6.6 — Ruby 3.3.11 → 4.0.6 upgrade

**Goal:** move off Ruby 3.3 (security-maintenance only, EOL ~March 2027) onto the current stable 4.0 series, as a standalone PR between steps — never mixed with feature work. Branch: `chore/ruby-4-0-6`.

### 6.6.1 The version pins — `.ruby-version` is the single source of truth

Exactly three files pin Ruby, and two of them just mirror the first:

- `.ruby-version` — read by mise on the Mac, by RuboCop (no `TargetRubyVersion` is set, deliberately), and by every CI job (`ruby/setup-ruby@v1` with no explicit `ruby-version:` input). Editing this one file repoints all five CI jobs and the Mac toolchain.
- `Dockerfile` — `ARG RUBY_VERSION`, base `docker.io/library/ruby:$RUBY_VERSION-slim` (production).
- `.devcontainer/Dockerfile` — `ARG RUBY_VERSION`, base `ghcr.io/rails/devcontainer/images/ruby:$RUBY_VERSION`.

There is no `ruby` directive in the Gemfile and no `RUBY VERSION` section in `Gemfile.lock` — nothing else to touch. `Gemfile.lock` still changes on the first `bundle install`: `BUNDLED WITH` jumps to the Bundler that ships with the new Ruby, and the platform-tagged native gems (`pg`, `nokogiri`, `ffi`) re-resolve.

### 6.6.2 Why 4.0.6, not 4.0.7 (latest at the time)

The Rails devcontainer image lags upstream Ruby releases by a patch or two. Rule: **pin the newest version published in *both* registries** (`docker.io/library/ruby` and `ghcr.io/rails/devcontainer/images/ruby`) so dev, CI, and prod run the identical Ruby. Bumping later is a trivial repeat of this PR — recorded follow-up: go to 4.0.7+ when the devcontainer image publishes it.

### 6.6.3 The Mac needs the upgrade too

Deploys run from the Mac (§8.5), so before any `bin/kamal deploy` after this merges:

```bash
mise install          # reads the new .ruby-version (libyaml already present per phase-0 setup)
bundle install        # so the bin/kamal binstub resolves under the new Ruby
```

### Gotchas

- **First deploy is slow.** The Kamal build cross-compiles amd64 via QEMU on the arm64 Mac and every native gem (`bcrypt`, `bootsnap`, `msgpack`, `nio4r`, `puma`, …) recompiles against the new Ruby ABI; the `-j 1` bootsnap precompile steps are the choke point. This is one-time cost, not a hang.
- **First suspects if something breaks after the bump,** in order: stale bootsnap cache (`rm -rf tmp/cache/bootsnap*`), then RuboCop/parser needing a floor bump for new-Ruby syntax (`bundle update rubocop-rails-omakase rubocop parser prism`) — surfaces in the `lint` job, not at runtime.
- The dev container must be rebuilt (VS Code "Rebuild Container"); `postCreateCommand` handles `bundle install` + Playwright browsers.

**Done when:** all three pins agree; full suite green inside the rebuilt container (`bin/rubocop`, `bin/brakeman`, `bin/bundler-audit`, `bin/prepare_test` + `bin/rspec --exclude-pattern "spec/system/**/*_spec.rb"`, `bin/rspec spec/system`); CI green on all five jobs; post-merge deploy from the Mac serves https://openvisit.ca with a working staff login (exercises bcrypt + rotp on the new ABI) and clean `bin/kamal app logs`.

---

## Step 7 — Manual booking flow

**Goal:** staff create, reschedule, cancel, and progress appointments from the calendar. Patient picker backed by Step 2 search, service picker with overrides resolving, conflicts rendered as usable errors, `Audit.record` on every mutation. Deliberately boring — every hard guarantee already exists.

### 7.1 Branch: `step/7-manual-booking`

### 7.2 Controller

`Staff::AppointmentsController` (all staff roles):

| Action | Behavior | Audit event |
|---|---|---|
| `new` | form; prefilled `starts_at`/`practitioner_id` from calendar-slot link params | — |
| `create` | `Appointment.book!`; on `Conflict` re-render form with the error | `appointment.created` |
| `show` | detail: patient, service, snapshotted price/duration, status, buffer | `appointment.viewed` (shows patient data) |
| `edit` | reschedule form (new date/time; practitioner/service changes are cancel-and-rebook in Phase 1 — say so in the UI) | — |
| `update` | `reschedule!`; `Conflict` → re-render | `appointment.rescheduled` (metadata: old/new times) |
| `cancel` (member POST) | `cancel!` | `appointment.cancelled` |
| `transition` (member POST, `to:` param) | `transition_to!` for arrived/completed/no_show; `InvalidTransition` → 422 flash | `appointment.status_changed` (metadata: from/to) |

All audit calls: `actor: Current.user, subject: appointment`; metadata carries ids/times/statuses, never names. Times: the form submits one `datetime-local` field, parsed **in the location's zone**:

```ruby
starts_at = @location.tz.parse(params[:starts_at])   # never Time.zone.parse / Time.parse
```

The server's zone must not exist in this codebase's vocabulary — every wall-clock ↔ instant conversion goes through the location.

### 7.3 Form UX (server-rendered, minimal moving parts)

- **Patient picker:** a search field inside a `turbo_frame` — typing + submit re-renders the frame with `Patient.search(q)` results (Step 2, already audited as `patient.searched` — reuse the same search action or a lean `picker` action that audits identically); clicking a result fills a hidden `patient_id` and shows the chosen name. No Stimulus autocomplete required; a submit-button search inside the frame is fine for Phase 1.
- **Service picker:** select of active services. **Practitioner select:** bookable users. Below them, a read-only "Duration / Price / Buffer" line rendered from `service.duration_minutes_for(practitioner)` etc. — server-rendered on frame refresh (or simply shown after validation errors); resist the temptation to duplicate the resolver in JavaScript.
- **Time:** `datetime-local` input (+ the calendar's slot links prefill it via query params: clicking an empty 10:15 slot on Dr. X's Tuesday column links to `new` with those params).
- **Conflict rendering:** `Conflict` → form re-renders with "That time conflicts with an existing booking for this practitioner" beside the time field, everything else intact. No availability suggestions — that's Phase 2 by design.
- Calendar (Step 6) gets: slot-click → `new` links, appointment-click → `show`, and on `show`: Reschedule / Cancel / Arrived / Completed / No-show buttons per current status (render only legal transitions using `Appointment::TRANSITIONS`).

### Specs to write

- Request specs per action: happy paths write the right rows **and** the right audit events; conflict create/update re-renders 422 with the message and persists nothing; invalid transition → 422; cancel then rebook same slot succeeds end-to-end at the controller level.
- Timezone: a booking submitted as `2026-11-01T09:00` local (fall-back day) for the Toronto location stores the correct UTC instant (`14:00Z` — EST after 2 a.m.) — the single highest-value time spec in the phase.
- System specs (Capybara on the Playwright driver per `spec/support/capybara.rb` — Step 6.5): book from an empty calendar slot through patient search to confirmation and see it on the calendar; attempt an overlapping booking and read the conflict error; cancel from `show` and watch the slot free up. Follow the existing system specs' host/driver conventions exactly.
- Cross-tenant: booking with another tenant's `patient_id`/`service_id` → 404 (RLS/scoping makes them unfindable — assert the controller surfaces 404, not 500).

### Gotchas

- `datetime-local` submits no timezone — that's the point; parse with the location's zone, and spec the DST-ambiguous case above (Rails' `tz.parse` picks the first occurrence for ambiguous fall-back times — acceptable; note it in the code comment).
- Prefill params from calendar links are user input — validate `practitioner_id` resolves to a bookable resource in-tenant, don't trust it into `book!` blind (it 404s naturally via scoped `find`; keep it that way).
- Buttons for transitions must be `button_to` (POST), never links — idempotency and CSRF.
- Don't let the reschedule form offer practitioner/service edits "for free" — changing those changes price snapshots; cancel-and-rebook keeps the invariant story clean (recorded as deliberate Phase 1 scope).
- *(Recorded during Step 7 build, 2026-09-17)* `book!`/`reschedule!` must open **savepoints** (`transaction(requires_new: true)`), not plain nested transactions: the staff controllers run inside `with_tenant_transaction`, and a plain nested block *joins* that transaction — a `PG::ExclusionViolation` then poisons the whole request, so the rescued `Conflict` re-render dies with `PG::InFailedSqlTransaction` (a 500 instead of the 422). Same mechanics as the Step 5 spec-side `expect_conflict` savepoint, surfacing in production code the moment a controller rendered after a rescued conflict. Found red-first by the Step 7 conflict request specs.
- The patient-picker turbo frame must live **outside** the booking `<form>` (nested forms are invalid HTML and browsers silently unnest them); the chosen `patient_id` hidden input still submits with the booking form via the input's `form="booking_form"` attribute, and it keeps that association across frame re-renders.

**Done when:** suite green; system specs pass in the dev container — run and show output; full dev walkthrough: sign in → calendar → book via slot click with patient search → see it render → attempt overlap → clean error → reschedule → mark arrived → completed; every mutation visible in `audit_entries` with PHI-free metadata; CI green (both jobs, system included); PR notes any UX judgment calls.

---

## Step 8 — Hardening pass and phase exit

**Goal:** idle-session timeout, demo-able seeds, the human isolation review, droplet deploy + smoke test, and the phase exit gate.

### 8.1 Branch: `step/8-hardening-and-exit`

### 8.2 Session timeouts (decision record: 30 min idle / 12 h absolute)

On `Session`:

```ruby
class Session < ApplicationRecord
  belongs_to :user

  IDLE_TIMEOUT     = 30.minutes
  ABSOLUTE_TIMEOUT = 12.hours

  def expired? = updated_at < IDLE_TIMEOUT.ago || created_at < ABSOLUTE_TIMEOUT.ago
end
```

In `Authentication#find_session_by_cookie` (or a small wrapper in `resume_session` — keep the concern's existing shape): a found-but-expired session is destroyed and treated as absent, which routes the user to login via the existing `request_authentication`. A valid session is `touch`ed to advance the idle clock — but only when `updated_at` is staler than ~1 minute, so busy navigation isn't a write per request. The TOTP-challenge `pending_user_id` flow is a Rails session value, not a `Session` row — it already dies with `reset_session`; no change.

Specs (`travel_to`): active use keeps a session alive past 30 total minutes; a 31-minute gap kills it; constant activity still dies at 12 h; expired session cookie → redirected to login and the row is gone.

### 8.3 Seeds → demo dataset

Promote the Step 6 seeds to a coherent demo: per tenant, 3–4 practitioners with distinct service/override mixes, 15–20 patients, 4–6 weeks of past+future appointments across all statuses, both zones (Toronto/Vancouver tenants). Idempotency stays mandatory (`db:seed` twice = no-op, no `Conflict` raises). This dataset is what the developer demos with — optimize for "looks like a real clinic week."

### 8.4 Isolation review (human double-check the meta-spec should make boring)

In the PR description, produce and check off:

- The output of `SELECT table_name FROM information_schema.columns WHERE column_name = 'tenant_id' AND table_schema='public' ORDER BY 1` against the expected Phase 1 list: `appointment_line_items, appointments, audit_entries, locations, notes(✗ gone), patients, practitioner_services, recovery_codes, reservations, resources, services, tenants(✗ no tenant_id — it IS the boundary), totp_credentials, users`.
- Exemption list still exactly `%w[users]`.
- Every Phase 1 table has a `spec/isolation/*_isolation_spec.rb` applying the shared example.
- One full breakage drill on a Phase 1 table (disable RLS on `patients` in a test-DB psql session → suite red in the right places → `bin/prepare_test`).
- `git grep -n "inspect\|to_json" app/ | grep -i patient` returns nothing suspicious (PHI-in-logs sweep, judgment applies).
- `config.filter_parameters` covers every encrypted column name added this phase.

### 8.5 Deploy + smoke test (from the Mac, not the container)

```bash
eval "$(mise env)"; export KAMAL_REGISTRY_PASSWORD=… POSTGRES_PASSWORD=…
bin/kamal deploy
```

Pre-deploy check: `SELECT COUNT(*) FROM reservations` on the droplet DB is 0 before the Step 5 migration runs there (it contains a `TRUNCATE reservations` guard — expected no-op; TRUNCATE, not DELETE, because FORCE RLS binds the droplet's owning app user and a DELETE with no tenant set would silently match zero rows). Smoke test on production: sign in (TOTP), create a patient, book/reschedule/cancel an appointment on the calendar, verify audit rows, verify the second tenant sees none of it. **Known recorded TODOs that remain open (do not silently absorb them into this step):** droplet two-role mirror (`OPENVISIT_RUNTIME_DB_PASSWORD`, entrypoint-migration decision — Phase 0 deferral) and the staging destination — both are **Phase 2 entry tasks** per the decision record; re-record them in the PR so they can't slip.

> **Correction (2026-10-05):** the "FORCE RLS binds the droplet's owning app user" reasoning above is wrong. Production connects as `postgres` (`config/database.yml`), which the `postgres:17` image creates as a superuser, and superusers bypass RLS entirely, `FORCE` included. A tenant-less DELETE there would have matched *every* row, not zero. TRUNCATE was still the right call, but for the wrong reason. Production's database RLS backstop is not active until Phase 2 Step 1 moves the app to the runtime role (`phase-2-build-order.md`).

### 8.6 Concurrency polish: the deadlock loser gets a `Conflict`, not a 500

Recorded 2026-07-12 from a CI flake on PR #13 (Step 5 review fixes): two transactions inserting *mutually conflicting* reservations inside the same few-millisecond window can each find the other's uncommitted row during the exclusion-constraint check and wait on each other — Postgres then aborts one with `PG::TRDeadlockDetected` instead of the usual `PG::ExclusionViolation`. The "exactly one admitted" invariant holds either way (the loser is rejected), but two things handle the loser wrong today:

- `Appointment.book!`/`reschedule!` rescue only converts `PG::ExclusionViolation` → `Appointment::Conflict`; a deadlock loser surfaces as a raw `ActiveRecord::Deadlocked` (a 500). Extend the rescue to treat `PG::TRDeadlockDetected` the same — the deadlock loser is by definition conflicting, so `Conflict` is the semantically correct answer.
- The Step 4 true-concurrency spec (`spec/models/reservation_overlap_spec.rb`, "exactly one admitted") expects only `ExclusionViolation` from the losing thread and flakes when the deadlock path wins the race (observed once on CI 2026-07-12; 15/15 green locally, rerun passed). Accept `Deadlocked` as an equally valid rejection for the loser — the invariant under test is "exactly one row admitted", not which error class rejected the other.

TDD note: the deadlock interleaving can't be forced deterministically from spec code, so the model change is covered by asserting the rescue mapping directly (raise a stubbed `Deadlocked` inside the transaction) rather than by reproducing the race. In production traffic this window is vanishingly rare in Phase 1 (staff-only booking) but becomes real once Phase 2 online booking lets patients race for the same freshly-opened slot — land this before Phase 2 entry at the latest.

### 8.7 Deactivation → resource cascade (decision recorded 2026-09-17, open since Step 4)

**Decision (developer-approved, don't re-litigate):** deactivating a user is one act — "this person no longer works here" — so it also deactivates their practitioner resource. Independent switches were rejected: they leave a trap where `users.deactivated_at` and `resources.deactivated_at` disagree, and `Appointment.book!`'s guard reads only the resource's flag (`Resource.active.practitioner.find_by!`), so a deactivated user with a stale-active resource is still bookable at the model layer today (the controllers cover for it via `User.bookable` — the model must not depend on that).

Deliver in this step:

- `Staff::UsersController#deactivate` also sets the user's resource `deactivated_at` (when they have one), in the same transaction as the session destroy. **Reactivate does NOT auto-restore bookability** — the admin re-grants it explicitly via the existing "Make bookable" button (safer default: returning staff don't silently reappear on the booking form).
- Belt and suspenders in `book!`: merge `User.active` into the resource lookup (one line) so the model-layer entrance refuses a deactivated user even if a cascade bug ever reintroduces the half-state. Regression spec at the model layer: plant the half-state directly (deactivated user, still-active resource) and assert `book!` refuses.
- **Future appointments are kept, not auto-cancelled** (my call, recorded here — flag in the Step 8 PR for review): auto-cancel is destructive and loses the rebooking work list; Phase 3 owns patient notification. Their reservations keep blocking slots until staff resolves each one, which requires they stay *reachable*: the calendar roster must include practitioners who still have future non-cancelled reservations even when no longer bookable (roster scope becomes `bookable OR has future non-cancelled reservations`; the booking form's practitioner select stays strictly `User.bookable`). The deactivation flash reports the count of future appointments needing attention.
- Specs: cascade sets both flags atomically; reactivate leaves the resource deactivated; deactivated-but-encumbered practitioner still renders a calendar column (and their appointments' show/reschedule/cancel keep working); they never appear in the booking form select; roster drops them once their last future reservation is resolved.

### Phase 1 exit checklist

- [x] CI green; suite runs as `openvisit_runtime`; system specs green in the dev container and CI (Playwright driver, Step 6.5)
- [x] Every Phase 1 table via `add_tenant_scoping`, shared isolation example applied, exemption list still `%w[users]`, one breakage drill re-verified this phase
- [x] Patient PHI encrypted at rest (verified in psql), deterministic only on `email`, `filter_parameters` covers all new fields, no PHI in logs or audit metadata
- [x] Read-auditing live: patient views/searches and calendar views leave audit rows; every appointment mutation audited
- [x] Double-booking impossible **by constraint**: adversarial suite incl. concurrency green; buffer semantics proven; only `cancelled` frees a slot; deadlock loser maps to `Conflict` (§8.6)
- [x] Price/duration snapshotted at booking; reservations writable only through derivation
- [x] Calendar DST-correct in the location's zone (both transition dates in the spec set)
- [x] Staff mgmt: invite via one-time link, deactivation immediate **and cascading to the resource** (§8.7, future appointments kept + reachable), 2FA-reset button live, admin-only gates enforced
- [x] Sessions: 30 min idle / 12 h absolute, spec'd
- [x] `Note` scratch model fully retired
- [x] Deployed to the droplet; smoke test passed; demo seeds presentable
- [x] Phase 2 entry TODOs re-recorded: staging destination, droplet two-role mirror, wildcard TLS (from Phase 0), buffer-tail rendering on the calendar (deferred from Step 6/7 — cosmetic only, the constraint already enforces buffers; land it with Phase 2's availability rendering, which must reason about buffer spans anyway)
- [x] No secrets in Git history

When every box is checked, Phase 1 is complete: the scheduling core exists, its guarantees are database-enforced and continuously verified, and Phase 2 (public booking + availability computation) builds on a calendar that is already correct.

**Signed off 2026-10-01.** Main at `84a6810` (PRs #37, #38, #39 merged), deployed to the droplet. Each box was re-checked against fresh evidence, not the step PRs' self-reports:

- **CI and suite:** CI green on main; 373 examples pass locally on `84a6810` as `openvisit_runtime` (`config/database.yml`), with the 7 Playwright system specs included.
- **Isolation:** the `tenant_id` tables queried in the test DB match the expected list exactly, all ENABLE + FORCE RLS except `users` (`RLS_EXEMPT_TABLES = %w[users]`); `notes` is gone. Every Phase 1 table has its isolation spec. The `patients` RLS-disable breakage drill ran 2026-09-18 (PR #37).
- **PHI:** dev-DB `patients.first_name`/`email` are ciphertext; `email` is the only deterministic column. Audit metadata keys are ids, dates, counts and status names only, in dev and in production.
- **Secrets:** all 135 commits on every ref scanned; only spec-fixture passwords. `config/master.key` was never committed, and `.kamal/secrets` holds env/file references only.
- **Deploy and TLS:** valid Let's Encrypt certs on `openvisit.ca`, `app.`, `clinic-a.` and `clinic-b.` (PR #38 registered the subdomains; before that the staff portal had never been reachable in production). HTTP 301s to HTTPS. The session cookie is `secure; httponly; samesite=lax`, and HSTS is set.
- **Production smoke test (§8.5):** two tenants and their admins were created through the console invitation flow, since the production DB had no tenants. As the clinic-a admin: sign-in with TOTP enrollment, location, service, bookable, patient, then book, reschedule and cancel. Audited per tenant: clinic-a has `appointment.created/rescheduled/cancelled`, `patient.created/viewed/searched`, `calendar.viewed`, `login.succeeded`; clinic-b has `login.succeeded` and `patient.searched` with every `result_count` = 0, and `patients=0 appointments=0`.

Follow-ups found during exit (not blockers; land with or before Phase 2 entry):
- Production has no tenant/admin bootstrap task; this exit created both by hand in the console. Onboarding a real clinic needs a sanctioned path (rake task or admin surface), and the clinic's subdomain must be appended to `deploy.yml` `proxy.hosts` until the wildcard-TLS task lands.
- Production HSTS is `max-age=63072000` without `includeSubDomains`, although the production config sets `subdomains: true` and a local probe of that config emitted it. Each host still sends its own header; find what drops the directive.
- clinic-b has no location yet, so its calendar 404s (`Location.first!`). That's expected for an empty tenant, but the first-run experience for a new clinic should guide the admin to create a location.
- Phase 0's checklist claimed "TLS valid on apex + `app.`" and "Two seeded tenants", but neither was true in production until this exit. Future exit gates should verify against production, not dev.
