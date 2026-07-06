module TenantScopedJob
  extend ActiveSupport::Concern

  included do
    # Convention: first argument of a tenant-scoped job is tenant_id.
    # Same two layers as the request cycle: acts_as_tenant + the RLS
    # setting, transaction-local (SET LOCAL) so it survives pooling.
    around_perform do |job, block|
      tenant = Tenant.find(job.arguments.first)
      ActiveRecord::Base.transaction do
        ActiveRecord::Base.connection.exec_query(
          "SELECT set_config('app.current_tenant', $1, true)", "SQL",
          [ tenant.id.to_s ]
        )
        ActsAsTenant.with_tenant(tenant) { block.call }
      end
    end
  end
end
