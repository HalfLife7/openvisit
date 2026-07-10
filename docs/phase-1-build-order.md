# Phase 1 — Build Order & Rationale

Companion to `scheduling-saas-plan.md` (§6 is the domain-model spec this phase implements; §7 places Phase 1 in the roadmap). This document covers **what to build, in what order, and why** — the same altitude as `phase-0-build-order.md`. Step-by-step implementation detail lives in `phase-1-implementation-guide.md`, written up front (2026-07-09) with the pre-step decision round resolved; per-step deviations get recorded there as steps execute.

**Entry gate:** the Phase 0 exit checklist (implementation guide, final section) is fully checked and the last Phase 0 PR is merged. Phase 1 does not start on an unproven foundation.

**Guiding principle:** Phase 0 made isolation provably correct; Phase 1's job is to build the scheduling core *on top of those patterns without ever stepping around them* — and to get the database-level overlap guarantee (the exclusion constraint) in place and adversarially tested **before** any booking UI exists, for the same reason RLS landed before features: retrofitting a guarantee is an audit, building on one is routine.

**Definition of done for Phase 1:** a staff user at a seeded clinic signs in (TOTP and all), manages a patient roster whose PHI is encrypted and whose reads are audited, defines services with per-practitioner overrides, and books / edits / cancels appointments on a staff calendar where double-booking is **impossible by database constraint** — with every new table passing the isolation meta-spec automatically, and CI green throughout. No public booking page, no availability computation — that's Phase 2.

---

## Inherited obligations (every step, non-negotiable)

Phase 0 exists so that these are cheap. Each Phase 1 step uses them as it is built, never retrofitted:

- Every new tenant-owned table goes through **`add_tenant_scoping`** (fail-closed RLS included). The isolation meta-spec picks it up automatically; the exemption list stays at one entry (`users`).
- Every controller action that reads or writes patient data calls **`Audit.record`**. Phase 1 is where read-auditing (accounting-of-access) becomes real, starting with patient records.
- Every migration adding a PHI field also updates **`config.filter_parameters`**. Log IDs, never attributes.
- Encrypted fields flow through the **`KeySource`** seam; deterministic mode only for fields that must be queried.
- Background jobs touching tenant data use **`TenantScopedJob`**.
- One step per session, one branch + one PR per step (`step/N-…`), gate verified before done — unchanged from Phase 0 discipline.

## Decisions to settle before the affected step (plan §9 open items)

Small decision round, not a build step — each is needed by a specific step below:

1. **Appointment lifecycle statuses** (needed by Step 5) — e.g. booked → confirmed → arrived → completed / cancelled / no-show; which statuses free the reservation (the exclusion constraint's predicate already assumes `cancelled` does).
2. **Staff idle-session timeout** (needed by Step 8) — PHI-handling app; sessions should not live forever.
3. **Staging environment** (decide when, not just whether) — a second Kamal destination on the droplet is the cheap version; matters more once Phase 2 exposes a public surface.

---

## Step 1 — Locations and staff roles

Create `Location` (belongs to Tenant, **carries the timezone**) and add roles to `User` (admin / practitioner / reception), with a minimal staff-management UI: list users, invite, deactivate — which is also the home the Step 8 (Phase 0) admin 2FA-reset has been waiting for (it shipped route + controller + specs only).

**Why first:** everything downstream hangs off these two. The location's timezone is the reference frame for every calendar render and every future availability computation (plan §6 — DST bugs come from treating this casually), and roles are the authorization vocabulary every subsequent controller needs. Both are small; landing them first means no later step has to fake them.

## Step 2 — Patients: the first real PHI table

Create `Patient` with encrypted PHI fields (name, date of birth, contact details, health-card number) — deterministic encryption **only** on the lookup field (email), non-deterministic everywhere else — plus per-tenant patient search, and `Audit.record` on **views**, not just writes.

**Why this early, before anything scheduling-shaped:** this is the step where every Phase 0 pattern meets real data for the first time — encryption via `KeySource`, `filter_parameters` extended, read-auditing wired in, tenant scoping via the helper. Proving the full PHI discipline on one simple CRUD surface is far easier than proving it mid-scheduling-complexity. It also retires the Phase 0 scratch model: `notes.lookup_email` was explicitly a stand-in for `patients.email` — once patients exist, the scratch model goes.

**Deliberate scope limit:** roster management only (create, edit, search, view, soft-delete). Retention/purge machinery stays out until the lawyer-confirmed policy work (plan §5) — but soft-delete lands now so nothing hard-deletes patient rows from day one.

## Step 3 — Services, practitioner overrides, and booking-rule columns

Create `Service` (default duration, buffer, price, `online_bookable` flag) and `PractitionerService` (nullable per-practitioner duration/price overrides), plus the layered booking-rule columns: non-null defaults on `Tenant`, nullable overrides on `Service`, and the "most specific wins" resolver (plan §6).

**Why now:** appointments snapshot price and duration *from* services, so services must exist first. The booking-rule columns and `online_bookable` flag are dormant until Phase 2 (they govern the public surface) — but they cost almost nothing to carry now, and landing them with the model avoids a Phase 2 migration-and-backfill round on a table that's already load-bearing.

## Step 4 — Resources, reservations, and the exclusion constraint

Enable `btree_gist`, create `Resource` (practitioner-backed only for now; the shape accommodates rooms/equipment later with no schema change) and `Reservation`, and land the **exclusion constraint** — then attack it: concurrent-insert tests, overlapping-range tests, cancelled-status tests, proving the database itself rejects double-booking under race conditions.

**Why before appointments exist:** this constraint is the backbone of the entire scheduling core (plan §6) — the Phase 1 analogue of Phase 0's RLS step, and it gets the same treatment: build the guarantee bare, prove it adversarially in isolation, *then* build on top. If the constraint's semantics are wrong (buffer handling, status predicate, range bounds), far better to discover that against a bare table than under a booking UI.

**The two invariants established here, tested from day one:**
- Reservations span **service time + buffer** (the constraint must see buffers, or manual booking can silently book inside them).
- Reservations are **derived, never edited directly** — enforced in code from the first commit of Step 5, so the Appointment↔Reservation duplication never gets a chance to drift.

## Step 5 — Appointments and line items

Create `Appointment` (status per the lifecycle decision, `source: staff` for now) and `AppointmentLineItem` with **price and duration snapshotted at booking time**, and implement the derivation: creating / rescheduling / cancelling an appointment creates / moves / releases its reservations, atomically, with constraint violations surfaced as clean conflict errors rather than exceptions.

**Why here:** this is the domain heart of the phase — everything before it was its prerequisites, everything after it is UI over it. Model-level first, UI-free: the invariants (snapshotting, derivation, status↔reservation coupling) are all testable without a single view, and Step 6–7 then render an already-correct core.

## Step 6 — Staff calendar (read-only)

A day/week calendar per practitioner (Hotwire; server-rendered), displaying appointments **in the location's timezone**, with DST-transition dates explicitly in the test set.

**Why read before write:** rendering is where timezone handling actually gets exercised — building the read view first surfaces those bugs on seeded data, before the booking flow can create corrupted-looking real data. It also forces the seed file to grow realistic appointment fixtures for both tenants, which every later step benefits from.

## Step 7 — Manual booking flow

Staff create, reschedule, and cancel appointments from the calendar: patient picker (search from Step 2), service picker (with practitioner overrides resolving correctly), conflict rejection rendered as a usable error, `Audit.record` on every mutation.

**Why last of the features:** it's the thinnest layer — by this point double-booking is impossible (Step 4), pricing is snapshotted (Step 5), and the calendar renders correctly (Step 6). The booking flow is deliberately boring; that's the payoff of the ordering.

## Step 8 — Hardening pass and phase exit

Idle-session timeout (per the decision round), seed data matured into a demo-able two-tenant dataset, an isolation-suite review confirming every new table is covered (meta-spec should have enforced this all along — this is the human double-check), and a deploy + smoke-test on the droplet.

**Definition of done check:** run the Phase 1 exit gate (to be written into the implementation guide, mirroring Phase 0's checklist) — deployed, CI green, isolation proven over the grown schema, double-booking demonstrably impossible.

---

## What Phase 1 deliberately excludes

Recorded so each reads as a choice, not an omission (phase placement per plan §7):

- **Public booking site and availability computation** — Phase 2. Availability (shifts ∩ reservations ∩ rules) only matters when patients self-book; staff pick times directly, guarded by the constraint.
- **Shift rules, exceptions, and breaks** — land with availability (Phase 2 computation needs them; management UI is Phase 4). The staff calendar in Phase 1 shows appointments, not working-hours shading.
- **Recurring series (`AppointmentSeries`)** — the model is fully designed (plan §6) and nothing in Phase 1 blocks it, but materialization + exception/split editing is a project of its own. Sequence it deliberately after the single-appointment core is stable.
- **Rooms and equipment as active constraints, waitlist holds** — Phase 4; `Resource`/`Reservation` already accommodate both.
- **Social login (Google/Apple)** — plan says Phase 1–2; it's additive convenience with no security weight, so it should never displace a scheduling step. Pick it up only if there's slack.
- **Email confirmations** — Phase 2 (SES setup has real lead time; budget it then).

The Phase 0 pattern repeats one level up: the least visibly rewarding steps (1–5) come before the calendar ever renders. When the UI finally appears in Step 6, it lands on a core where the hard guarantees already hold.
