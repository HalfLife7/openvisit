# Clinic Scheduling SaaS — Planning Document

A multi-tenant scheduling platform for Canadian health practitioners (massage therapy, optometry, and similar regulated professions), modelled loosely on Jane. This document captures the decisions made so far and the roadmap to build from. It is a living plan — revise it as reality intrudes.

---

## 1. Product vision & scope

**What it is:** SaaS sold to many small, independent Canadian clinics. Each clinic is a tenant. Scheduling is the wedge; long-term direction is feature parity with Jane (including eventual billing), but that is a multi-year horizon, not a spec.

**What v1 is *not*:** Not billing, not insurance claims, not a native mobile app, not US/EU customers. These are deliberately deferred or out of scope.

**Customer profile:** Local businesses and individual practitioners. Many small tenants, not a few large ones. This profile drives several architecture decisions below (especially multi-tenancy).

**Builder profile:** Solo developer, working with heavy AI assistance, prioritizing a stack and structure that can be *thoroughly understood and personally owned* — because the developer is the sole reviewer and debugger of everything that ships.

---

## 2. Tech stack

| Layer | Choice | Why |
|---|---|---|
| Framework | **Ruby on Rails 8** | Developer's existing fluency; conventional "majestic monolith" patterns that AI assistance matches well; mature ecosystem. |
| UI | **Hotwire (Turbo + Stimulus)** | Responsive, app-like UX without a separate SPA/API. One codebase, server-rendered. Massive scope reduction for a solo founder. |
| Database | **PostgreSQL** | The real engine of this app. RLS, exclusion constraints, `timestamptz`, JSON. Stack-independent value lives here. |
| Background jobs / cache / websockets | **Solid Queue / Solid Cache / Solid Cable** (Rails 8) | Runs on Postgres — no Redis to operate and secure. One fewer piece of infrastructure for a solo founder. |
| Field encryption | **ActiveRecord Encryption** (built-in) | Native PHI field encryption, with deterministic mode for fields that must stay queryable. No extra library. |
| Tenant scoping | **acts_as_tenant** gem | Automatic `tenant_id` scoping on every query as the primary isolation layer. |
| Hosting | **DigitalOcean droplet, Toronto (TOR1)** | Canadian data residency from day one; lower cost than AWS `ca-central-1`. |
| Deployment | **Docker + Kamal** | Rails 8's default deploy path: containerized app pushed to a bare droplet with zero-downtime deploys and automatic Let's Encrypt TLS. |

The framework choice is close to interchangeable with Laravel for this app; familiarity is the deciding factor. The parts that actually carry the product (Postgres schema, isolation, availability logic) are stack-independent.

### Hosting, deployment & data layer

**Deployment:** Rails 8 generates a production `Dockerfile` by default and ships with **Kamal**, which pushes the container to a DigitalOcean droplet in **Toronto (TOR1)** — satisfying the PIPEDA/PHIPA residency point at lower cost than AWS. DO publishes the same price in every region, so Toronto carries no premium.

**Postgres hosting — phased deliberately:**
- **Dev / staging / demo:** **self-managed Postgres** on the droplet. Chosen intentionally as a learning environment (fits the understand-everything ethos) — *never with real patient data*.
- **Production:** **DO Managed Postgres**, once there are multiple customers. The managed service offloads the genuine tail-risks of self-hosting: automated backups *and tested restore* (PITR), automatic failover, OS/engine patching, encryption at rest and in transit, and built-in PgBouncer pooling. For ~$15/mo single-node (~$30/mo with a standby for HA), this is the right call for PHI in production — the dollar savings of self-hosting are trivial next to the operational tail-risk absorbed.
- *Why self-managed is a tail-risk, not a workload:* steady-state effort is near zero (Postgres is rock-solid), but you personally own the rare, high-stakes failures — disk-full from WAL/log growth, single-node host failure with no auto-failover, and (the quiet killer) untested backups that don't restore. For clinical records a failed restore is permanent data loss *and* a reportable breach. Acceptable to learn on; not acceptable under production PHI.

**Connection pooling — design for transaction mode from day one.** DO Managed Postgres includes PgBouncer, so it's a feature to switch on, not infrastructure to run. Adopting transaction-mode pooling from the start is free *if* three things are in place (all good practice regardless):
1. **Transaction-local tenant setting** — `SET LOCAL app.current_tenant` inside a transaction wrapping each request and each job (this is also exactly what RLS wants; see §4).
2. **`prepared_statements: false`** in `database.yml` — Rails uses server-side prepared statements by default; transaction-mode pooling reassigns connections underneath them. Disabling is the no-surprises fix (negligible perf cost).
3. **Migrations + session-stateful work via the direct connection, not the pool** — migrations use session advisory locks; `LISTEN/NOTIFY` and `WITH HOLD` cursors also need a persistent session. DO provides both a pooled and a direct connection string; run the app through the pool, migrations through direct.
   *(Session-mode pooling needs none of the above but multiplexes connections far less aggressively — fine at low connection counts, but transaction mode is the target once efficiency matters, and we're designing for it anyway.)*

**Redis — deferred, possibly indefinitely.** The Solid stack (Queue/Cache/Cable on Postgres) covers jobs, cache, and websockets at this scale. Adding Redis later is an adapter swap, not an architectural change, so there's nothing to design around now. Revisit only if metrics show it: very high job throughput, extremely hot in-memory cache paths, high-fanout websockets, or adopting a gem that assumes it. Not anticipated for this workload.

**Rough cost baseline:** MVP ~$21/mo (1 GiB droplet + single-node managed Postgres); a modest small-production setup (~$24/mo droplet + managed Postgres) sits under ~$50/mo before HA.

---

## 3. Compliance & legal posture

**This is not a feature you build — it's a posture you maintain.** Scope it correctly and revisit as the customer base changes.

- **In scope:** PIPEDA (federal) **plus provincial health-privacy law**. In Ontario that means **PHIPA**, which is stricter and more specific than PIPEDA for health data. Design to PHIPA as the baseline since it is stringent and Ontario is the largest market.
- **Initial market: Ontario only (decided).** **Quebec is explicitly out of the initial market** — it carries the strictest private-sector privacy law in Canada (Law 25) plus French-language requirements that would affect the booking UI itself. Entering Quebec later is a deliberate expansion decision (legal + i18n work), not a config change.
- **CASL** (Canada's Anti-Spam Legislation) governs commercial electronic messages. Transactional confirmations/reminders are generally fine, but anything drifting toward marketing — recall campaigns, "we miss you" messages, review requests — needs CASL-compliant consent tracking and unsubscribe handling. Design consent capture into the communications layer (Phase 3) from the start. *(To be expanded in a dedicated compliance deep-dive document.)*
- **Out of scope (for now):** HIPAA (US law — only relevant if US clinics are onboarded) and GDPR (only relevant for EU customers). Do not build to these reflexively.
- **Vendor vs. custodian & the data-processing agreement:** The *clinic* is the health information **custodian**; the vendor is its **agent / service provider**. This requires a **written data-processing agreement with each clinic** (one lawyer-drafted template offered to all, not a per-clinic negotiation).
  > ⚠️ **Not legal advice — have a Canadian privacy lawyer draft this.** My role here is to help you arrive prepared.
  - **Flag to raise explicitly with the lawyer:** because you provide the electronic infrastructure custodians use to handle PHI, you may qualify as a **Health Information Network Provider (HINP) under Ontario PHIPA**, which carries specific statutory duties (plain-language description of services and safeguards, breach notification to custodians, an available assessment of your services, an electronic audit log). Other provinces use "information manager" language (Alberta HIA, Manitoba PHIA) with parallel duties. Confirm whether you're a HINP — it changes your obligations.
  - **Typical DPA contents:** roles/definitions; permitted purposes (process only on the custodian's instructions, no secondary use); safeguards (encryption, access controls, audit logging); **sub-processors** (Twilio, DigitalOcean, email provider — disclosed and flowed down); breach-notification process and timelines (so the custodian can meet *their* obligations); Canadian data residency; assistance with individual access/correction requests; return/deletion of data on termination (ties to retention); audit rights (SOC 2 supports these later).
- **Data residency:** Host in a Canadian region from day one (DigitalOcean Toronto / TOR1). Moving later is painful.

**The posture items that are ongoing work, not roadmap items:**
- **SOC 2** — an audit process pursued once there are real customers and data, requiring evidence collected over a multi-month observation window.
- **99.9% uptime** — an SLO that comes from infra and on-call practice, not from a feature.
- **256-bit encryption** — a property of the encryption choices below, not a deliverable.

---

## 4. Multi-tenancy architecture

**Decision: shared-schema, single database, with two layers of isolation.**

Given many small tenants, database-per-tenant and schema-per-tenant are both rejected — they create migration sprawl, connection management burden, and (for schemas) Postgres degradation at high counts. That operational tax is exactly wrong for a solo founder serving lots of small shops.

**Two layers of defense (defense in depth):**

1. **Application layer (primary):** `acts_as_tenant` adds a `tenant_id` filter to every query by default. The current tenant is resolved per request (subdomain or session) and set in a request-scoped context.
2. **Postgres RLS (backstop):** Row-level security policies filter by `tenant_id` so a bug in the application layer is still caught by the database. RLS reads the current tenant via `current_setting('app.current_tenant')`, set **transaction-locally** (`SET LOCAL`, inside a transaction wrapping each request and each job) so it survives transaction-mode connection pooling — see the pooling note below.

> **As built (Phase 0 Step 7, 2026-07-07):** one deliberate exemption to layer 2 — the `users` table has app-layer scoping but **no RLS policy**, because staff login on the flat `app.` surface is inherently pre-tenant (the tenant is only known *after* the user row is read; a fail-closed policy would make sign-in impossible). Mitigation: second-factor secrets (TOTP secret, recovery-code digests) live in separate fully-RLS'd tables read only after the tenant is known, and the isolation test suite enforces RLS on every other tenant-owned table via a one-entry exemption list. Details: implementation guide, "Step 7 decisions."

**Sharp edges to handle early:**
- **Background jobs and scheduled tasks do not carry request context.** The current tenant must be set explicitly inside every job. A job that forgets is a job that can leak.
- **Connection pooling (decided):** transaction-mode PgBouncer is the target from day one, so the tenant variable **must** be set transaction-locally (`SET LOCAL`), never as a session-level `SET` — a session `SET` silently won't persist across a transaction-mode pool. This is also the cleaner RLS pattern regardless. See the pooling checklist in §2.
- **Escape hatch:** if a single large tenant ever demands hard isolation, that one tenant can be peeled into its own database later. For this customer profile, that day likely never comes.

### Booking surface & URL architecture

**Decision (Option C): per-tenant subdomains for patient booking, a single flat subdomain for the staff app, kept as separate origins — covered by one wildcard cert.**

How clinics use it: the provider drops a "Book Now" link on their own website pointing at their page on the platform. The redirect itself is trivial — nothing to build. The decisions that matter are the URL shape and the origin separation.

| Surface | URL | Audience | Notes |
|---|---|---|---|
| Patient booking | `clinic-abc.openvisit.ca` | Mostly anonymous | Subdomain is *required* here — it's how the tenant is identified before login. Also the branded booking site (per-tenant logo/colours). |
| Staff app | `app.openvisit.ca` *(flat)* | Authenticated | Tenant resolved from the logged-in user, with an in-app clinic switcher for anyone working at multiple clinics. |

- **Why this shape:** a single-level wildcard `*.openvisit.ca` covers **both** `clinic-abc.openvisit.ca` *and* `app.openvisit.ca`, because both are single-level subdomains — so we get a **browser-enforced origin boundary between the anonymous public surface and the PHI-handling staff surface for the price of one wildcard cert** (no second cert level needed). This was the deciding factor over collapsing both onto one origin (see below).
- **Why separate origins matter (the reason this isn't just cosmetic):** if the public booking page and staff app shared an origin, an XSS on the public page would run *inside the staff origin* — and the browser would attach the staff session cookie to its requests automatically. `HttpOnly` cookies and Rails CSRF tokens do **not** stop this (same-origin JS can act as the staff user and read the CSRF token from the DOM). The public page is the higher-exposure surface — anonymous traffic, rendering tenant-controlled branding and intake-form content — so it's the likeliest XSS vector. Separate origins convert "XSS on booking page → potential PHI breach" into "XSS on booking page → contained to the booking page." It's a free structural layer on top of the escaping/CSP discipline you'd do anyway.
- **Host-only cookies (required):** set session cookies host-only (no `Domain=.openvisit.ca` attribute), or a parent-domain cookie is shared across all subdomains and quietly defeats the separation.
- **Keep booking and staff as distinct contexts** beyond just the origin: different threat models, middleware, and session handling. The anonymous booking flow shouldn't touch the authenticated session at all.

**TLS certs:** wildcard certificates are **free** via Let's Encrypt (a nonprofit CA) — location is irrelevant, since a CA is a global service not priced by geography. Wildcard issuance uses the DNS-01 challenge (an automated DNS TXT record). With Option C you need **only one wildcard, `*.openvisit.ca`** — $0/year. (Paid commercial wildcards ~$70/yr exist but buy only warranties/trust seals not needed here.)

> **Decided (Phase 2 decision round, 2026-10-05): per-host certificates through the pilot; the wildcard lands before self-serve clinic signup.** The origin design above is unchanged; only the certificate mechanics are deferred. kamal-proxy issues a free Let's Encrypt certificate per host listed in `deploy.yml` (HTTP-01, self-renewing), so onboarding a clinic means appending its host and deploying. Kamal can't issue a wildcard itself, loads provided certificates from secrets, and doesn't document wildcard host routing. The wildcard therefore means a separately owned DNS-01 renewal setup whose failure breaks every clinic at once, which isn't worth it for hand-onboarded design partners. Until it lands, HSTS stays host-only (no `includeSubDomains`). Details: `phase-2-build-order.md`, decision 2.

**Custom-branded booking site — phasing:**
- **v1 (Phase 2):** per-tenant theme settings on `clinic-abc.openvisit.ca` — logo upload, primary/accent colours.
- **Premium end-state (later):** bring-your-own-domain (`book.clinicabc.com` CNAME'd to the platform, with automated ACME/Let's Encrypt TLS provisioning). Don't architect this away — but it's not v1.

---

## 5. Security architecture

### Field-level encryption (PHI)
- Use **ActiveRecord Encryption**. Encrypt only genuinely sensitive fields — patient name, date of birth, contact details, health-card number, clinical notes, intake responses. Do **not** encrypt fields needed for sorting, joining, or operational filtering.
- Use **deterministic encryption** for fields that must be looked up (e.g. email for "find this patient"); non-deterministic for everything else.
- At-rest disk encryption from the managed database is table stakes but does **not** protect against an app-level compromise — field-level encryption is the meaningful layer.

**Key management (decided path):**
- **Start with Rails built-in** ActiveRecord Encryption keys (in Rails credentials, unlocked by `RAILS_MASTER_KEY` injected at deploy via Kamal secrets — never committed). Adequate and simple for Phase 0 and dev/demo.
- **Abstract the key source behind a small key-provider interface** from the start, so migrating later isn't a re-encryption scramble.
- **Move to KMS-backed envelope encryption with per-tenant keys before carrying real production PHI across multiple customers** (same milestone as the move to managed Postgres). Per-tenant keys are what enable **crypto-shredding** — destroying a key to render a tenant's or patient's data unrecoverable, including inside immutable backups (this is the clean answer for true purge; see retention below).
- Practical wrinkle: DigitalOcean has no first-class KMS. Production "KMS" means either **AWS KMS in `ca-central-1`** (keeps key material in Canada; a cross-provider call) or self-hosted **Vault** (more ops burden). Decide at that milestone; the abstraction protects the option until then.

### PHI in logs & observability
The goal is **not logging PHI**, not encrypting logs — an encrypted log the app can read is readable by whatever compromises the app, and at-rest encryption of the disk/log service is already the passive backstop. The hierarchy: (1) keep PHI out, (2) restrict access + short retention, (3) at-rest encryption underneath.

- **`config.filter_parameters`** extended with all PHI fields (`name`, `date_of_birth`, `health_card`, `email`, `phone`, `address`, `note`, ...). Matching is substring-based (`:name` catches `first_name`). **Convention: every migration adding a PHI field also updates this list** — same standing rule as `Audit.record`.
- **Log IDs, never attributes.** `filter_parameters` covers request params, not hand-written logging — `logger.info("Booked for #{patient.name}")` or `.inspect` on a model (which dumps *decrypted* values of encrypted fields) are the real leak paths. `"appointment #{appt.id} / patient #{patient.id}"` is equally debuggable.
- Production `log_level: :info` (`:debug` logs SQL bind values — another leak path). Short log retention via logrotate (weeks, not years — the audit table is the audit trail; logs are not).
- **Error tracking: Sentry.** `send_default_pii` stays false (its default); Sentry respects `filter_parameters`; add a `before_send` scrubber as the last line (PHI can ride inside exception *messages*, e.g. interpolated validation errors) and enable server-side scrubbing with the PHI field list. Sentry SaaS is US-hosted — with scrubbing, no PHI should reach it, but list it as a **sub-processor in the DPA**; self-hosted Sentry is the escape hatch if a compliance review demands it.
- Uptime monitoring (external ping service) supports the 99.9% SLO posture.
- *Placement (decided 2026-10-05):* Sentry and uptime monitoring (including certificate-expiry checks) land in **Phase 2 Step 2, alongside staging** — before any public page exists, with the scrubber proven by a spec. See `phase-2-build-order.md`, decision 9.

### File storage
**Active Storage → DigitalOcean Spaces, Toronto (TOR1)** — S3-compatible object storage in the same Canadian region as everything else ($5/mo for 250 GiB). Needed for clinic logos (Phase 2) and intake-form attachments (Phase 3); the latter are **PHI**, so the same residency requirement as the database applies, and Spaces-TOR1 satisfies it on one provider. Attachment access must go through authenticated, tenant-scoped, audited controller actions (signed URLs, never public buckets).

### Audit logging
- **Log reads of PHI, not just writes.** Health-privacy regimes generally require accounting-of-access: who *viewed* a patient record and when. This is expensive and must be designed in, not bolted on.
- Keep the audit trail **append-only** and ideally outside the same tenant write path so it cannot be tampered with by the context being audited.

### Soft deletes + retention

> ⚠️ **Not legal advice.** The specific retention periods below are illustrative and *must* be confirmed against each regulatory college's current bylaws, per province, with a Canadian privacy lawyer. Treat this as how to *structure* the system, not as the final rules.

- Soft delete is trivial and recoverable. **Retention is a legal question, not a technical one.**
- Periods are set **per profession, per province** by the regulatory colleges. Common Ontario pattern: ~10 years after last interaction for adults; for minors, ~10 years after they reach the age of majority. Massage therapy, optometry, and physiotherapy can each differ, and provinces differ again — so this is **configurable data, never hardcoded**.
- **Model:** a retention policy keyed by `(profession, jurisdiction)` expressing (a) minimum duration, (b) clock-start event (last interaction date), (c) the minor rule (retain until age-of-majority + duration). Purge-eligibility = `last_interaction + duration`, or the minor calculation, whichever is later.
- **Lifecycle states:** active → soft-deleted (recoverable) → purge-eligible (window elapsed) → purged. Soft delete and legal purge are distinct operations needing different authority.
- **Legal hold** overrides purge eligibility entirely: on any complaint, investigation, or litigation, records freeze regardless of the clock. Easy to forget; not optional.
- **Purge is deliberate, logged, and reviewed** — never a silent cron that hard-deletes patient records. Under-retention violates college rules; over-retention leaves more sensitive data to be breached.
- **Purge via crypto-shredding** (see key management above): destroy the record's/tenant's key to render data unrecoverable even in immutable backups you can't surgically delete from.

### Authentication & identity

**Staff / practitioners / admins:**
- Sign in via **email/password OR social login (Google + Apple)** — the staff member's choice.
- **App-level TOTP is enforced on top, regardless of how they authenticated.** This is the key move: because the *platform* owns the second factor, MFA is guaranteed for everyone with PHI access — which you could *not* rely on if you delegated to Google's own 2FA (you can't enforce that a user has enabled it). Social login is a convenience layer, never a substitute for the MFA guarantee.
- Apple sign-in works fine on the web (no native app needed) and its private-relay email is a good privacy fit for healthcare.

**Patients — the rules that are easy to get subtly wrong:**
1. **Never gate the first booking behind login.** Allow **guest booking** (name, email, phone). *Offer* an optional account (Google/Apple/email) afterward for managing and rebooking. Forcing account creation at the moment of booking costs bookings.
2. **The login identity is not the patient record.** In healthcare the clinic's chart *is* the patient — the custodian's source of truth — and a social login is just an authentication convenience that must **link to** that record. ⚠️ **Watch case:** a patient books as a guest, then later signs in with a personal Gmail/Apple ID whose email doesn't match what the clinic has on file → risk of two records for one human. So OAuth must **match-and-link to an existing patient record** (via verified email, or clinic-side linking), never blind-create a new one. Keep scopes minimal: `openid`, email, basic profile — nothing more.
3. **Per-clinic patient accounts** (decided). One person who is a patient at clinic A *and* clinic B gets a separate account/record under each custodian. Simpler, better isolation, cleaner privacy story. A unified platform-level patient identity is explicitly *not* built — it would mean the platform itself holds the sensitive fact that person X is a patient at both clinics, which the clinics don't share with each other. Treat unification as a deliberate future decision, not a default.

> **Decided for guest booking (Phase 2 decision round, 2026-10-05):** the public form collects first name, last name, email, phone and date of birth only — no health-card number, address, or free-text note (those come at the visit or via Phase 3 intake forms). A guest booking is **pending until email-confirmed**, holding its slot for 30 minutes (§6 holds). **No `Patient` row exists before confirmation**; the typed details are held separately, encrypted. On confirmation, the booking links to an existing chart only on an exact match of verified email + first name + last name + date of birth — email alone is not enough, because families share addresses — and anything else creates a new patient flagged for staff duplicate review, with a staff merge action. The guest is never told whether they matched, and typed details never overwrite the chart. Details from bookings never confirmed are deleted when the hold expires (lawyer question in §9). Details: `phase-2-build-order.md`, decisions 5–7.

**2-step verification (decided): TOTP + recovery codes.** Enforced app-level TOTP for staff, *plus* single-use recovery codes — not TOTP alone. Without a recovery path, a lost/wiped phone locks a staff member out of PHI and forces a manual admin reset, which is itself a social-engineering attack vector. Design: generate 8–10 codes at enrollment, show once, store **hashed** (bcrypt/argon2), each consumable once, regenerable (invalidating the old set). Keep an admin-reset path for someone who loses phone *and* codes, gated behind strong identity verification and full audit logging. `rotp` handles the TOTP math (or `devise-two-factor` on Devise); recovery codes are just hashed tokens. Passkeys/WebAuthn are a stronger phishing-resistant upgrade later, but TOTP + recovery codes is the correct v1.

> **As built (Phase 0 Step 7, 2026-07-07):** email/password + enforced TOTP + 10 single-use recovery codes shipped (social login still Phase 1–2). The admin 2FA-reset path is deliberately deferred to Step 8 so it lands *with* the audit logging it requires. Note the `users`-table RLS exemption recorded in §4's tenancy section — a consequence of flat-surface login being pre-tenant. Details: implementation guide, "Step 7 decisions."

### Notifications, email & SMS (decided approach)
- **Email provider: AWS SES** (~$0.10/1k emails — effectively free at this volume; Postmark's $15/mo isn't justified for very low sending volume). What SES makes *your* chores, accepted knowingly: domain auth (DKIM/SPF/DMARC), a sandbox-exit production-access request (budget a couple days' lead time), and **mandatory bounce/complaint handling** (SNS → webhook marking bad addresses do-not-send; AWS suspends senders who ignore this — and surfacing bounced patient emails to clinics is functionality the app wants anyway). Use `ca-central-1`. Keep sending behind the ActiveJob notification service — if deliverability ever becomes a headache, Postmark is a mailer-config swap, not a rewrite.
- **SMS provider: Twilio** (familiar; pricing is roughly commoditized ~$0.0075/segment + ~$1/mo per number, so provider choice is low-stakes).
- **Number/registration:** app-sent (A2P) messages to Canada need a registered/verified number — unverified toll-free numbers to the US/Canada are blocked, and 10DLC long codes need brand/campaign registration or face filtering/fees. A **verified toll-free number** is the simplest path for transactional reminders. Budget lead time for verification before relying on SMS in production.
- **PHI stays out of the message body.** SMS is unencrypted and shows on lock screens; even "appointment at [clinic]" can reveal health information. Reminders carry only clinic name, date/time, and a link to the secure portal — never service, condition, or clinical detail. This is a PIPEDA/PHIPA safeguard and a sub-processor consideration for the DPA.
- **Patient-facing email follows the same rule** (decided 2026-10-05), with one addition: the practitioner's name. Clinic name and location address, date/time, practitioner name, and links; never the service name or anything the patient typed. Inboxes get shared, previews show on lock screens, and a service name alone can reveal health information. Full details sit on the clinic-origin page behind the link. See `phase-2-build-order.md`, decision 8.

---

## 6. The scheduling core (the genuinely hard part)

Availability and booking is one of the trickier domains in software. This is where to slow down.

### Design principle: unify practitioners, rooms, and equipment as bookable resources

A practitioner, a room, and a piece of equipment all follow the same rule: *this thing is booked for an interval and can't be double-booked.* Rather than special-casing each, model all three as **Resources**, and have an appointment create one **Reservation** per resource it consumes. This means a **single** exclusion constraint covers *every* kind of double-booking uniformly, and adding a new resource type later needs no schema change. (Tradeoff accepted deliberately: slightly more join-heavy queries than denormalized `room_id`/`equipment_id` columns — worth it for the uniformity.)

### Prevent double-booking at the database level

A Postgres **exclusion constraint** (via the `btree_gist` extension) so the database itself rejects overlapping reservations for a resource — no race condition, no gap in application logic to slip through:

```sql
ALTER TABLE reservations
  ADD CONSTRAINT no_overlap_per_resource
  EXCLUDE USING gist (
    resource_id WITH =,
    tstzrange(starts_at, ends_at) WITH &&
  )
  WHERE (status <> 'cancelled');
```

Build the schema around this — it's the backbone that makes overlap-safety a database guarantee rather than an application discipline.

**Two rules that keep the constraint honest (decided):**
- **Buffers live inside the reservation.** The practitioner's Reservation spans **service time + buffer**; the Appointment's displayed times stay service-only. Otherwise the constraint can't see buffers, and any code path that skips the availability computation (e.g. staff manual booking) could silently book inside another appointment's buffer.
- **Reservations are always derived, never edited directly.** They're created/updated/cancelled *only* through their Appointment. `Appointment` and `Reservation` both carry times and status by necessity — without this rule, that duplication becomes a drift-bug source (e.g. a cancelled appointment whose reservation still blocks the slot).

### Time handling
- Store all times as `timestamptz` (UTC) **plus** the location's timezone.
- DST will produce bugs if timezone is treated casually. Always compute against the location's zone, especially for recurring shifts and series (below).

### Availability is computed, not stored
Real-time availability = (practitioner working hours ∩ room/equipment availability ∩ service rules) **minus** existing reservations, buffers, and breaks. Never materialize future slots — there are infinitely many and they'd go stale. Compute them for the window the patient is viewing:

1. Resolve **recurring shift rules** for that weekday, in the location's timezone (weekly baseline pattern, effective-dated, so patterns can change over time).
2. Apply **date-specific exceptions** (vacation, one-off extra shift).
3. Subtract **breaks** (unavailable sub-blocks within a shift). *(Decided 2026-10-05: no separate break entity — a recurring break is the gap between same-day shift blocks and a one-off break is a partial-day exception, so this step is absorbed into steps 1–2.)*
4. Subtract **existing reservations**, plus service buffers.
5. Chunk remaining free time into bookable start-slots at the configured granularity, respecting lead-time and booking-horizon rules (§ config layering, below).

Rooms/equipment/selective-availability tags widen the intersection later — not MVP, but the computation shape already accommodates them via Resources.

### Waitlist needs holds — and a hold IS a Reservation
When a slot frees, a temporary hold prevents two waitlisted patients from claiming it — but the hold must live **inside the exclusion constraint's protection**, or an ordinary online booker can grab the slot while it's held. So a hold is not a separate entity: it's a **Reservation with `status: 'held'` and an `expires_at`**, created through the same table the constraint guards. It's either promoted to a real booking or expired by a cleanup job. (This is also why the constraint's predicate excludes only `cancelled`/expired statuses — `held` still blocks.)

> **As built / decided (Phase 1 constraint; Phase 2 decision round, 2026-10-05):** the predicate is exactly `status <> 'cancelled'`. An exclusion constraint's predicate must be immutable, so it can't compare `expires_at` to `now()`, and an expired hold keeps blocking until it's flipped to `cancelled`. Expiry is therefore a lazy release of stale holds inside the booking transaction plus a periodic sweeper job. **Pending online bookings are the first users of holds** (Phase 2): a guest booking awaiting email confirmation holds its slot for 30 minutes. The waitlist reuses the same mechanism in Phase 4.

### Pricing & line items — snapshot at booking time
Per-practitioner pricing (decided): a **Service** holds the clinic's default duration/buffer/price; **PractitionerService** carries optional per-practitioner overrides (e.g. new-grad RMT $110, 15-year RMT $135, clinic owner $150 — same service, different price per practitioner; null = inherit the service default).

An **Appointment must snapshot price and duration at booking time** onto its line items, not just reference the service — so a later price change doesn't retroactively alter an already-booked (and eventually invoiced) appointment. This also gives add-ons a natural home: an Appointment has many **AppointmentLineItems** (one primary service + zero or more add-ons), each with its own snapshotted duration/price. Total appointment length = sum of line-item durations + buffers. Each line item is the future seam for a `Charge`, without building billing now.

### Recurring series
Because overlap-safety lives on concrete Reservations, a series can't stay virtual — each occurrence must become a real Appointment with its own reservations. Two-tier model:

- **AppointmentSeries** — the recurrence definition: practitioner, patient, service, location, time-of-day, an rrule-style rule (frequency/interval + `count` or `until`), and a `materialization_window` for open-ended series.
- **Appointment** — each concrete occurrence, carrying `series_id`.

**Materialization:**
- **Finite series** ("block of 6 sessions") — expand all occurrences up front.
- **Open-ended series** — materialize a rolling window; a scheduled job tops it up as time passes. Window size is **configurable at the tenant level** (30/60/90 days, 6 months, 1 year), since most clinics want one consistent horizon.

**Edit/cancel scope — three distinct operations** (same problem calendar apps solve with "this event / this and following / all events"):
- **This occurrence only** — edit the single `Appointment` row directly and flag it `series_exception: true`. A later series-wide edit must *skip* flagged exceptions, or it would silently overwrite a patient's deliberate change.
- **This and all following** — **splits the series**: cap the original series to end before this occurrence, start a new `AppointmentSeries` from here with the changed attribute (e.g. new practitioner), re-materializing (and re-checking conflicts for) its own occurrences.
- **Entire series** — edit/cancel all occurrences at once (future ones, typically; past occurrences are usually left alone).

**Partial conflicts at series creation:** some occurrences will collide with existing bookings when a series is expanded — correct behavior, since the exclusion constraint rejects only those specific inserts. Resolution order for v1:
1. **Try an alternate time the same day** — offer the practitioner's actual free slots near the requested time on the colliding date.
2. **Otherwise skip** — leave a gap in the series.
3. **Every skipped occurrence lands in an "unresolved conflicts" list** for staff to revisit later (reassign, pick a different day, or leave unbooked). Skipping without this surfacing step would silently lose appointments.

### Booking-rule configuration — layered, tenant → service
Minimum lead time, booking horizon (how far ahead patients can book), cancellation window, and slot granularity are **nullable columns on `Service`, with non-null defaults on `Tenant`.** Resolution is "most specific wins": look for a value on the service; if null, fall back to the tenant default. Example: tenant default cancellation window = 24 hours; "Initial Consultation (90 min)" overrides to 48 hours since it's a harder slot to refill; every other service just inherits the tenant default. No separate config table needed — just nullable columns and a resolver. (Left extensible to a location/practitioner layer later if a clinic asks for finer control, but not built now.)

### Online-bookable toggle
A boolean per **Service** (extensible to per-practitioner) controlling whether it's exposed on the *public* booking page, independent of whether it exists internally. Lets a clinic, e.g., allow online self-booking for "Initial Assessment" only while "Follow-Up" stays staff-scheduled, or keep a specialist off the public page entirely while remaining fully bookable by reception.

### Core data model

```
Tenant (the clinic/account)
  has_many Locations, Users, Patients, Services
  booking-rule defaults: min_lead_time, booking_horizon, cancellation_window, slot_granularity
  series_materialization_window (30/60/90d, 6mo, 1yr)

Location            -> belongs_to Tenant; has timezone; has_many Resources (Rooms, Equipment)

User                 -> belongs_to Tenant; role (admin/practitioner/reception/etc.)
                        a practitioner is a User who is also a Resource (bookable)

Resource             -> polymorphic/unified: Practitioner | Room | Equipment
                        belongs_to Location (Rooms/Equipment) or Tenant (Practitioners)

Service              -> belongs_to Tenant; default duration, buffer, price
                        online_bookable: boolean
                        booking-rule overrides: min_lead_time, booking_horizon,
                          cancellation_window, slot_granularity (nullable -> inherit Tenant)

PractitionerService  -> join: User(practitioner) x Service
                        optional overrides: duration, price (null = inherit Service default)

ShiftRule            -> belongs_to Practitioner, Location; recurring weekly pattern,
                          effective_from/to, local wall-clock time
ShiftException       -> date-specific override (add or remove availability)
Break                -> DROPPED (Phase 2 decision, 2026-10-05): a recurring break is the gap
                          between same-day ShiftRule blocks; a one-off break is a ShiftException

Patient              -> belongs_to Tenant; PHI fields ENCRYPTED

AppointmentSeries    -> belongs_to Tenant, Practitioner, Patient, Service, Location
                        rrule (frequency, interval, count/until); materialization_window

Appointment          -> belongs_to Tenant, Patient, Location; optional series_id
                        starts_at/ends_at (timestamptz, UTC); status; source (online/staff)
                        series_exception: boolean

AppointmentLineItem  -> belongs_to Appointment, Service
                        snapshotted duration, price at booking time
                        (primary service + add-ons)

Reservation          -> belongs_to Appointment, Resource
                        starts_at/ends_at (spans service time + buffer for practitioners)
                        status: booked | held | cancelled ; expires_at (for holds)
                        EXCLUSION CONSTRAINT on (resource_id, tstzrange)
                        -> the single mechanism guarding practitioner/room/equipment
                           overlap AND waitlist holds
                        -> always derived from the Appointment, never edited directly

Waitlist             -> belongs_to Tenant, Patient, Service, Location; desired window
                        (a freed slot is offered via a held Reservation, above)
```

Even though billing is deferred, the `AppointmentLineItem` boundary is designed so a future `Charge` can attach without reshaping the core — this anticipates Canadian insurance flows (e.g. direct billing) without building them now.

### Deferred (post-MVP, but the model already accommodates them)
- **Group/class sessions** — not v1. A group session still reserves one Practitioner + one Room for the interval via the same Reservation mechanism; only the patient side changes from a single link to many-with-capacity. No rework needed to add later.
- **Rooms/equipment as active constraints, selective-availability tags** — Resource/Reservation already models these; wiring them into the availability computation and the public booking UI is Phase 4 work.

---

## 7. Phased roadmap

**Phase 0 — Foundations** *(expensive to retrofit — get isolation provably correct first)*
Multi-tenancy (`acts_as_tenant` + RLS), auth + 2FA, tenant onboarding, audit logging, encryption layer, base data model, Canadian hosting. No user-facing features until isolation is verified.

**Phase 1 — Scheduling MVP** *(the wedge)*
Practitioners, locations, services, internal staff calendar, appointments with DB-level overlap prevention, manual booking. No public site yet.

**Phase 2 — Online booking**
Branded public booking site, real-time availability, booking settings, email confirmations (SES). **Abuse protection for the anonymous booking surface:** rate limiting (rack-attack), and guest bookings treated as *pending until email-confirmed* (or at minimum confirmed-with-prominent-cancel-link) — an open write endpoint invites spam bookings, slot-squatting, and booking-as-harassment. Also lands the basics of working hours (weekly blocks + date exceptions — availability can't be computed without them; rich shift management stays Phase 4), production database-role parity, staging, and error/uptime monitoring. Build order and the settled decision round (2026-10-05): `phase-2-build-order.md`.

**Phase 3 — Communications** *(→ earliest real launch, see below)*
Email + SMS reminders (SES + Twilio, driven by Solid Queue), CASL-compliant consent capture, secure client portal and messaging, intake forms (attachments → Spaces).

**Phase 4 — Advanced scheduling**
Waitlist + notifications (holds as Reservations, per §6), rooms/equipment, shift/break management, add-on treatments, scheduled return-visit reminders, calendar subscriptions (iCal/Google — note: feeds are tokenized-but-unauthenticated URLs containing patient names; a PHI decision to make deliberately when built).

**Phase 5 — Reporting & analytics**
Client/appointment/billing reports, custom filters, exports, reviews & ratings, timesheets, Google Analytics integration.

**Platform billing (how the SaaS itself gets paid):** **Patient payments are entirely out of scope** — clinics collect from patients however they already do (their own POS/Square/cash/direct billing). This means **Stripe Connect is not in this project**: the platform never moves other people's money, only collects its own subscriptions from ~clinics. **Manual-first (decided):** the first 5–10 clinics are design partners, provisioned by hand and paid via **Interac e-transfer ($0 fees)** or a per-clinic **Stripe Payment Link** (~2.9% + $0.30 card / ~1% + $0.40 capped pre-authorized debit — PAD is the cheap option for recurring B2B) — whichever is less operational annoyance; zero architectural consequence either way. **Self-serve** (Stripe Billing at +0.7% of recurring volume, Checkout + Customer Portal, webhook-driven provisioning, `pay` gem, Stripe Tax at +0.5% once GST/HST-registered) comes **much later, well after Phase 3**. Cardinal webhook rule: payment is confirmed only by the webhook event, never by the user reaching a success page. Never delete tenant data on nonpayment — grace period → read-only → locked. *Meanwhile: build a toy subscription flow in Stripe **test mode** (free, full API — Stripe CLI for local webhooks, test clocks to fast-forward renewal/dunning cycles) so self-serve's mistakes are made for free before they're real.*

**Earliest real launch: end of Phase 3.** Clinics won't adopt without reminders; Phase 2 output is a pilot-able demo, Phase 3 completes the minimum sellable suite. (Decided — resist launching earlier.)

**Deliberately deferred / low priority:** patient self-check-in (explicitly low on the priority list — recorded here so it reads as a choice, not an omission).

**Cross-cutting / ongoing:** SOC 2 readiness, uptime/on-call, security reviews. Begin SOC 2 evidence collection once there are real customers.

---

## 8. A standing caution on AI-assisted velocity

Most of this app is exactly where AI assistance shines, and the 20x plan will genuinely accelerate it. But the security-critical core — **tenant isolation, RLS policies, encryption, audit logging** — is precisely the code where a subtle generated bug doesn't throw an error, it silently leaks one clinic's patient data into another's.

Own that core personally:
- Understand every line of the isolation and encryption layers.
- Write tests that **actively try to cross tenant boundaries** and assert they fail.
- Treat AI output in that core as un-done until adversarially verified.

Velocity everywhere else; deliberate scrutiny on the isolation layer.

---

## 9. Open items / next decisions

**Resolved:**
- [x] ~~Subdomain-per-tenant vs. path routing~~ → **per-tenant subdomains**, booking and staff as separate origins (§4).
- [x] ~~Staff app URL shape~~ → **Option C**: patient booking at `clinic-abc.openvisit.ca`, staff at flat `app.openvisit.ca`, one wildcard `*.openvisit.ca`, host-only cookies (§4).
- [x] ~~Per-clinic vs. unified patient identity~~ → **per-clinic patient accounts** (§5).
- [x] ~~Staff MFA approach~~ → email/password **or** social (Google/Apple), **plus** enforced app TOTP (§5).
- [x] ~~Hosting / deployment target~~ → **Docker + Kamal → DigitalOcean droplet, Toronto**; self-managed Postgres for dev/demo, **DO Managed Postgres in production** (§2).
- [x] ~~Connection pooling approach~~ → **transaction-mode PgBouncer from the start**, tenant set transaction-locally; checklist in §2.
- [x] ~~Redis~~ → **deferred** (Solid stack on Postgres); revisit only if metrics demand it (§2).
- [x] ~~SMS provider~~ → **Twilio**, verified toll-free number, PHI kept out of message bodies (§5).
- [x] ~~TOTP-only vs. TOTP + recovery codes~~ → **TOTP + recovery codes** (§5).
- [x] ~~Key-management approach~~ → **Rails built-in now (behind a key-provider abstraction) → KMS envelope + per-tenant keys before production PHI** (§5).
- [x] ~~Scheduling-core data model~~ → **Resource/Reservation unification, snapshotted line-item pricing, two-tier recurring series with exception/split editing, tenant→service booking-rule layering, online-bookable toggle** — full model in §6.
- [x] *(Review round)* ~~Waitlist hold race~~ → **holds are Reservations** (`status: held` + `expires_at`) inside the exclusion constraint (§6).
- [x] *(Review round)* ~~Buffer ambiguity~~ → **reservations span service time + buffer**; reservations always derived through the Appointment (§6).
- [x] *(Review round)* ~~Email provider~~ → **AWS SES** (superseding Postmark — volume too low to justify $15/mo; bounce-handling duties accepted, §5). ~~File storage~~ → **DO Spaces TOR1** (§5). ~~Logs/observability~~ → filter-don't-encrypt + Sentry with scrubbing (§5). ~~Platform billing~~ → **no patient payments / no Stripe Connect; manual-first via e-transfer or Payment Links; Stripe self-serve much later** (§7). ~~Launch marker~~ → **end of Phase 3** (§7). ~~Market~~ → **Ontario-first, Quebec explicitly out** (§3).
- [x] *(Phase 0 Step 7 build)* ~~Fail-closed RLS on `users` vs. pre-tenant login on the flat `app.` surface~~ → **Option 3 hybrid**: `users` is the single sanctioned RLS exemption (app-layer scoping only); TOTP secrets and recovery-code digests live in separate fully-RLS'd tables; isolation meta-spec carries the exemption list. Admin 2FA-reset deferred to Step 8 (audit). Details in the implementation guide, "Step 7 decisions" (§4/§5 as-built notes).
- [x] *(Phase 1 decision round, 2026-07-09)* ~~Phase 1 detail decisions~~ → appointment statuses **booked → arrived → completed, plus cancelled / no_show** (no `confirmed` until Phase 3 reminders; only `cancelled` frees the slot); staff sessions **30 min idle / 12 h absolute**; staging **at Phase 2 entry**. Details: `phase-1-implementation-guide.md`, decision record.
- [x] *(Phase 2 decision round, 2026-10-05)* ~~Online-booking design questions~~ → production migrates at startup under separate owner credentials, dropped before the web server starts; **per-host TLS through the pilot**, wildcard before self-serve (§4); basic working hours with **breaks as gaps** (§6); staff may book outside working hours with a warning, the public surface never; **pending-until-confirmed with a 30-minute hold** (§6); no patient row before confirmation, **strict email + name + DOB matching**, unconfirmed details deleted at expiry (§5); minimal guest form (§5); patient email follows the SMS rule plus practitioner name (§5); Sentry + uptime monitoring with staging (§5). Details: `phase-2-build-order.md`, decision record.
- [x] *(Phase 2 implementation guide, 2026-10-05)* ~~Detail decisions found while writing the guide~~ → any staff role may book outside working hours after the warning; each deployed environment gets its own non-superuser owner login (with `BYPASSRLS` for migrations) and runtime login, staging shares the Postgres server but can't open production's databases; **Active Storage tables are tenant-scoped** with the generic blob routes off, so Phase 3's patient attachments inherit a tenant-safe pipeline. Details: `phase-2-implementation-guide.md`, decisions 10–12.

**Open:**
- [ ] Confirm retention periods per profession/province with a **lawyer**; encode as configurable policy data (§5). Also confirm that an **unconfirmed online booking request** (guest details never confirmed by email) isn't a record the clinic must retain — Phase 2 deletes those details when the 30-minute hold expires.
- [ ] Have a **lawyer** draft the DPA template; confirm HINP status under PHIPA (§3). Sub-processor list now includes: DigitalOcean (droplet + Spaces + managed PG), AWS (SES), Twilio, Sentry, Stripe.
- [ ] **Wildcard TLS + HSTS `includeSubDomains`** before self-serve clinic signup (§4; deferred by the Phase 2 decision round).

---

*Status (2026-10-05): Phases 0 and 1 are complete (Phase 1 signed off 2026-10-01). Next is Phase 2 — online booking — per `phase-2-build-order.md` (decision round settled) and `phase-2-implementation-guide.md` (written in full 2026-10-05); steps start as the developer names them.*
