# Phase 0 — Build Order & Rationale

Companion to `scheduling-saas-plan.md`. This document covers **what to build, in what order, and why**. The step-by-step implementation details live in `phase-0-implementation-guide.md`.

**Guiding principle:** build a *walking skeleton* first (a thread running through every layer while the app is trivially small), then make tenant isolation **provably** correct, then add auth — and only then does anything feature-shaped begin.

**Definition of done for Phase 0:** a deployed, CI-protected app with two seeded tenants that passes a hostile isolation test suite, authenticates a staff user with TOTP + recovery codes, and audits + encrypts through established patterns. No appointments, no booking UI — that's Phase 1, and it lands dramatically faster and safer on top of this.

---

## Step 1 — `rails new`, Git, and CI on day one

Generate the Rails 8 app (Postgres), commit immediately, and stand up CI before writing any real code.

**Why first:** CI feels like ceremony when there's nothing to test, but its whole value is that it exists *before* the first important test. The isolation tests (Step 6) are only trustworthy if they run automatically on every change, forever — a suite you must remember to run is a suite that eventually doesn't run.

**Critical detail:** CI must run against **real Postgres**. The most important tests in this project (RLS policies, exclusion constraints) are Postgres-specific behavior and cannot be validated against anything else.

## Step 2 — Deploy "hello world" before building anything

Stand up the DigitalOcean droplet (Toronto), Dockerize, and Kamal-deploy a nearly empty app with TLS working on the real domain, including wildcard-cert subdomain routing.

**Why so early:** this is the walking skeleton. Debugging the deploy pipeline (code → container → droplet → DNS → TLS → browser) is vastly easier when the app is 50 lines than at 5,000 lines under launch pressure. Once it works, every future deploy is a boring non-event — which is exactly what deploys should be.

**Also established here:** Kamal secrets handling (`RAILS_MASTER_KEY` via ENV, never committed) — build the habit before there's anything sensitive to leak.

## Step 3 — Tenant model + subdomain resolution, seeded with TWO tenants

Create `Tenant`, resolve it from the subdomain (`clinic-abc.openvisit.ca`) for the public surface, stub the flat `app.openvisit.ca` staff surface, and seed dev with **two tenants from day one**.

**Why before everything else:** every other table will carry `tenant_id`, so Tenant must exist first. The deeper reason is the two-tenant seed: a single-tenant dev environment *cannot surface* isolation bugs. With Clinic A and Clinic B always present, cross-tenant leaks become visible in daily development, not only in tests.

## Step 4 — Application-level scoping (`acts_as_tenant`)

Wire in `acts_as_tenant`: set current tenant in the request cycle, apply it to every tenant-owned model, and configure it to **raise when a query runs with no tenant set** rather than silently returning everything.

**Why before RLS:** this is the primary, everyday isolation layer — normal Rails code becomes automatically tenant-scoped with no hand-written `where(tenant_id:)`. Having it working first also lets you verify RLS *independently* later: each layer can be proven to catch what the other misses.

**Why fail-loud:** the most dangerous state is a query running unscoped *silently*. A background job that forgot to set tenant should crash, not leak.

## Step 5 — RLS: the database backstop (with its two classic traps)

Enable row-level security on tenant-scoped tables; policies read `current_setting('app.current_tenant')`; tenant is set with `SET LOCAL` inside a transaction wrapping each request and each job (this is also what makes transaction-mode pooling safe — see plan §2/§4).

**Trap 1 — RLS does not apply to the table owner.** Postgres skips RLS for superusers *and* the role that owns the table (unless `FORCE ROW LEVEL SECURITY`). If Rails connects as the same role that ran migrations — the default lazy setup — the policies are silently not enforced while everything appears to work. Fix: **two database roles** (an owner/migration role and a lower-privileged `app` role Rails connects as) plus `FORCE ROW LEVEL SECURITY` as belt-and-suspenders.

**Trap 2 — the unset-variable case.** When `app.current_tenant` isn't set at all, the policy must match **nothing** (fail closed), never everything. Write and *test* that state explicitly.

**Why now, before any real data model:** retrofitting RLS onto twenty existing tables means auditing twenty tables of assumptions. Built now, every future migration adds the policy as routine — via a small migration helper so no table can forget.

## Step 6 — The boundary-crossing test suite (Phase 0's real deliverable)

Write tests that *attack* the isolation before anything is built on top. Everything before this step exists so this suite can exist. It should assert:

- With Tenant A set, ORM queries return only A's rows — and **raw SQL bypassing ActiveRecord** also returns only A's rows (the test that proves RLS specifically; `acts_as_tenant` cannot scope raw SQL).
- With app-level scoping deliberately disabled, **RLS alone** still blocks cross-tenant reads — proving the backstop works independently.
- **Writes** with the wrong `tenant_id` are rejected (RLS `WITH CHECK`), not just reads.
- **No tenant set** → app layer raises; RLS returns zero rows. Never "returns everything."
- A **background job** that doesn't set tenant context fails loudly.
- At the full request level: `clinic-a.openvisit.ca` can never render Tenant B's data.

**Test data note:** this step adopts `factory_bot_rails` for tenant-owned test records — factories write through the real application path (validations, `acts_as_tenant`, RLS as the runtime role), so building test data exercises the very layers under test, whereas fixtures bulk-insert raw SQL and bypass them. One discipline: factories never default a tenant silently. Details in the implementation guide §6.0.

**Why tests before features:** isolation bugs don't announce themselves — the app works fine *while leaking*. This suite converts "I believe isolation works" into "isolation is continuously proven on every commit," and it's the safety net that makes later AI-assisted velocity safe: generated code that subtly breaks scoping is caught by CI, not by a clinic.

## Step 7 — Staff authentication: sessions, TOTP, recovery codes

Rails 8's built-in authentication generator provides the session/password base; add TOTP (`rotp`) and hashed single-use recovery codes per plan §5. Social login (Google/Apple) waits until Phase 1–2 — it's additive convenience; TOTP is the part with security weight.

**Why auth *after* tenancy (against the common instinct):** users belong to tenants, and a login must establish *which tenant this session acts within* — so tenant plumbing must already exist for auth to attach to. Auth-first means rebuilding its tenant-awareness later.

**As built (2026-07-07) — one deliberate deviation:** `users` is the single sanctioned exemption from Step 5's fail-closed RLS, because login on the flat `app.` surface is inherently pre-tenant — the tenant is only known *after* the user row is read, so a fail-closed policy on `users` would make sign-in impossible. The trade ("Option 3 hybrid"): `users` keeps app-layer tenant scoping only, while the actual second-factor secrets (TOTP secret, recovery-code digests) live in separate fully-RLS'd tables that are only ever read after the tenant is known. The isolation meta-spec enforces RLS on every other tenant-owned table and carries the one-entry exemption list. Details and rationale: implementation guide, "Step 7 decisions."

## Step 8 — Audit-logging and encryption skeletons (thin, but real)

An append-only audit table behind a clean interface (`Audit.record(actor, action, subject)`) wired into a couple of real touchpoints (login; later, patient-record views), and ActiveRecord Encryption configured **behind the small key-provider abstraction** (plan §5), proven on one dummy encrypted + deterministic field.

**Why now, why thin:** both are cross-cutting concerns every future feature must call *as it is built*. Retrofitting read-auditing onto fifty controllers later is miserable; adding `Audit.record` to each new controller as you write it is free. The full accounting-of-access reporting isn't needed yet — the *pattern* must exist so nothing gets built without it.

---

## What Phase 0 deliberately excludes

No appointments, services, availability, or booking UI. Resisting the fun part is the discipline that makes the plan work.

**A mindset note for a first greenfield project:** this sequence front-loads the least visibly rewarding work, and there will be a stretch where the app "does nothing" despite real effort. That is by design and temporary. The payoff: when appointments arrive in Phase 1, they land where double-booking is impossible by constraint, leaks are impossible by two independently-proven layers, and every deploy is boring.
