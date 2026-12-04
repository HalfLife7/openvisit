# openvisit

Multi-tenant scheduling software for small Canadian health clinics (massage
therapy, optometry and similar practices). Each clinic is a tenant with its
own staff, practitioners, services and patients. It is in active
development and not yet used by real clinics.

Built with Rails 8, PostgreSQL and Hotwire, deployed with Kamal to a
DigitalOcean droplet in Toronto.

## Architecture highlights

Keeping one clinic's patient data away from every other clinic is the core
requirement, so isolation is enforced in the database, not just in Rails.

- **Row-level security on every tenant table.** PostgreSQL RLS policies
  (with `FORCE ROW LEVEL SECURITY`) filter rows by the tenant set for the
  current transaction.
- **Two database roles.** Migrations run as an owner role; the app and the
  test suite connect as a runtime role that cannot bypass RLS. The tests
  check that they are running as that role, so the policies are exercised
  on every run.
- **Fail-closed tenant scoping.** `acts_as_tenant` requires a tenant for
  every query, and with no tenant set the database returns nothing rather
  than everything. Specs in `spec/isolation/` actively try to read and write
  across tenants and expect to fail.
- **Double-booking is impossible at the database level.** Practitioners (and
  later rooms and equipment) are unified as Resources, and every booked
  block of time is a Reservation. A Postgres exclusion constraint rejects
  any two active reservations of the same resource whose time ranges
  overlap, so concurrent bookings cannot race past the check.
- **Field-level encryption** of patient details and TOTP secrets with
  Active Record encryption.
- **TOTP two-factor authentication** for all staff, with recovery codes.
- **Append-only audit log.** Every read or write of patient data records an
  audit entry. The model refuses updates and deletes, and the database
  revokes `UPDATE`/`DELETE` on the table from the runtime role.

## Status

- **Phase 0 (foundations)** — done: tenancy, RLS, auth with 2FA, audit
  logging, encryption, deployment.
- **Phase 1 (scheduling)** — done: locations, practitioners, services with
  per-practitioner overrides, patients, appointments, staff calendar,
  manual booking.
- **Phase 2 (online booking)** — in progress: production-parity database
  roles, then a public booking site per clinic with email confirmations.

## Running the tests

The project is set up for the included dev container
(`.devcontainer/`), which starts PostgreSQL alongside the app. Inside the
container:

```bash
bin/setup --skip-server   # install gems, prepare the development database
bin/prepare_test          # rebuild the test database and the runtime role's grants
bin/rspec                 # full suite, connecting as the runtime role
```

System specs drive a real browser through Playwright; run
`bin/setup_playwright` once first, or skip them with
`bin/rspec --exclude-pattern "spec/system/**/*_spec.rb"`.

Lint and security checks: `bin/rubocop`, `bin/brakeman`, `bin/bundler-audit`.
