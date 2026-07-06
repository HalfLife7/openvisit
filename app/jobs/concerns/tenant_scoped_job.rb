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
