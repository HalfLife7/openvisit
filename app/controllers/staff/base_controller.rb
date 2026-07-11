module Staff
  # Base for the authenticated staff surface (flat app. subdomain, plan §4
  # Option C). The tenant is NOT in the URL: it comes from the logged-in
  # user, so authentication must resolve before tenant context is set.
  # Callback order matters — require_authentication (from Authentication),
  # then set_tenant_from_current_user, then the around_action.
  class BaseController < ApplicationController
    include Authentication

    before_action :set_tenant_from_current_user
    before_action :require_totp_enrollment
    around_action :with_tenant_transaction

    private

    # Enforced TOTP for all staff (guide 7.2): a signed-in user who has not
    # finished enrollment can reach nothing but the enrollment flow.
    def require_totp_enrollment
      return unless Current.user
      redirect_to new_totp_enrollment_path unless Current.user.otp_required?
    end

    # The entire Phase 1 authorization story: admin-only staff management
    # (users, locations). Booking surfaces stay open to all staff roles —
    # no policy framework.
    def require_admin
      redirect_to staff_root_path, alert: "Not authorized." unless Current.user.admin?
    end

    def set_tenant_from_current_user
      # users is ORM-scoped but deliberately un-RLS'd (Step 7 decision);
      # this pre-tenant read is one of the sanctioned without_tenant sites.
      @current_tenant = ActsAsTenant.without_tenant { Current.user&.tenant }
    end
  end
end
