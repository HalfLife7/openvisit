module TenantResolvable
  extend ActiveSupport::Concern

  included do
    before_action :resolve_tenant_from_subdomain
  end

  private

  def resolve_tenant_from_subdomain
    sub = request.subdomains.first
    return if sub.blank? || sub == "app"   # app.openvisit.ca = staff surface (Step 7)
    @current_tenant = Tenant.find_by(subdomain: sub)
    head :not_found and return if @current_tenant.nil?
    # Cleared automatically after each request/job: ActsAsTenant::Current is
    # an ActiveSupport::CurrentAttributes, reset by the Rails executor.
    ActsAsTenant.current_tenant = @current_tenant
  end
end
