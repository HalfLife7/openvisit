# Shared base only — no tenant resolution here. Each surface wires its own
# (plan §4 Option C keeps them distinct contexts):
#   PublicController      — anonymous tenant subdomains, tenant from the host
#   Staff::BaseController — flat app. subdomain, tenant from the logged-in user
class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  private

  # Both isolation layers together: acts_as_tenant (ORM) and the RLS setting.
  def with_tenant(tenant, &block)
    ActiveRecord::Base.transaction do
      # set_config(..., true) is SET LOCAL — scoped to this transaction,
      # so it survives PgBouncer transaction pooling. Parameterized:
      # never string-interpolate the tenant id.
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL",
        [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant, &block)
    end
  end

  # Must run after the surface's tenant resolution has set @current_tenant.
  def with_tenant_transaction(&block)
    @current_tenant ? with_tenant(@current_tenant, &block) : yield
  end
end
