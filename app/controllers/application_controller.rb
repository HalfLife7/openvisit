class ApplicationController < ActionController::Base
  include TenantResolvable

  # Both isolation layers together: acts_as_tenant (ORM) and the RLS
  # setting. Must run after resolve_tenant_from_subdomain has set
  # @current_tenant, i.e. after the TenantResolvable include above.
  around_action :with_tenant_transaction

  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  private

  def with_tenant_transaction(&block)
    if @current_tenant
      ActiveRecord::Base.transaction do
        # set_config(..., true) is SET LOCAL — scoped to this transaction,
        # so it survives PgBouncer transaction pooling. Parameterized:
        # never string-interpolate the tenant id.
        ActiveRecord::Base.connection.exec_query(
          "SELECT set_config('app.current_tenant', $1, true)", "SQL",
          [ @current_tenant.id.to_s ]
        )
        ActsAsTenant.with_tenant(@current_tenant, &block)
      end
    else
      yield
    end
  end
end
