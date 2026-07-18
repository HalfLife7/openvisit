# Helpers for driving the RLS tenant setting from tests.
#
# Tests run inside a wrapping transaction (transactional fixtures), so
# set_config(..., is_local: true) — the parameterized SET LOCAL — lives for
# the REST OF THE TEST, not just a block. Every helper that sets the tenant
# therefore resets it to '' afterwards; the tenant_isolation policy maps ''
# to NULL via NULLIF, which matches no rows (fail-closed), same as unset.
module TenantRlsHelpers
  # RLS layer only: SET LOCAL app.current_tenant for the duration of the block.
  # Restores the PREVIOUS setting (not always '') so nesting works — e.g. a
  # lazy let() that runs its own as_tenant inside another as_tenant block.
  # '' maps to NULL via the policy's NULLIF and matches no rows (fail-closed).
  def with_rls_tenant(tenant)
    previous = current_rls_setting || ""
    set_rls_setting(tenant.id.to_s)
    yield
  ensure
    # If the block died mid-savepoint (an expected constraint rejection),
    # the connection is aborted and no command can run until the savepoint
    # rolls back — which itself reverts the transaction-local setting. Only
    # restore by hand on a healthy connection.
    set_rls_setting(previous) unless transaction_aborted?
  end

  # Both isolation layers together, exactly as the request cycle and
  # TenantScopedJob set them: acts_as_tenant (ORM) + RLS setting.
  def as_tenant(tenant, &block)
    with_rls_tenant(tenant) do
      ActsAsTenant.with_tenant(tenant, &block)
    end
  end

  # The one sanctioned way to plant tenant-owned test data: through the
  # factory, under both layers, as the runtime role — creating data itself
  # exercises what this suite proves.
  def create_patient!(tenant, **attrs)
    as_tenant(tenant) { create(:patient, **attrs) }
  end

  # The one sanctioned way specs plant reservations, re-routed through the
  # Step 5 derivation: reservations are DERIVED from appointments (plan §6),
  # so each one gets a stub appointment (unless the caller passes one) and
  # the create runs inside Reservation.derive — the constraint specs' own
  # semantics stay untouched.
  def create_reservation!(tenant, resource:, starts_at:, ends_at:, status: "booked", appointment: nil)
    as_tenant(tenant) do
      appointment ||= begin
        patient  = create(:patient, tenant:)
        location = create(:location, tenant:)
        create(:appointment, tenant:, patient:, location:, starts_at:, ends_at:)
      end
      Reservation.derive do
        create(:reservation, tenant:, resource:, appointment:, starts_at:, ends_at:, status:)
      end
    end
  end

  def current_rls_setting
    ActiveRecord::Base.connection.select_value(
      "SELECT current_setting('app.current_tenant', true)"
    )
  end

  private

  def transaction_aborted?
    ActiveRecord::Base.connection.raw_connection.transaction_status == PG::PQTRANS_INERROR
  end

  def set_rls_setting(value)
    ActiveRecord::Base.connection.exec_query(
      "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ value ]
    )
  end
end
