module Staff
  class SessionsController < BaseController
    allow_unauthenticated_access only: %i[ new create ]
    # Signing out must work for a signed-in-but-unenrolled user.
    skip_before_action :require_totp_enrollment
    rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: "Try again later." }

    def new
    end

    def create
      # Pre-tenant lookup — login is what determines the tenant, so this is
      # a sanctioned without_tenant site (users is un-RLS'd by design).
      # Email is unique across tenants (unique index on users.email_address),
      # so authenticate_by has exactly one candidate. Same-person-at-two-
      # clinics, when the clinic switcher (plan §4) lands, needs a membership
      # model, not a second users row.
      user = ActsAsTenant.without_tenant do
        User.authenticate_by(params.permit(:email_address, :password))
      end
      # A deactivated account fails sign-in exactly like a wrong password —
      # the generic alert must not leak account status.
      user = nil if user && !user.active?

      if user&.otp_required?
        # Two-step login (guide 7.2): the password alone never authenticates
        # an enrolled user. Park the id in the (reset) session — pending,
        # NOT authenticated — and demand the second factor.
        return_to = session[:return_to_after_authenticating]
        reset_session
        session[:return_to_after_authenticating] = return_to
        session[:pending_user_id] = user.id
        redirect_to new_totp_challenge_path
      elsif user
        # Not yet enrolled: sign in, but require_totp_enrollment corrals
        # every staff page into enrollment until TOTP is confirmed.
        start_new_session_for user
        # Explicit tenant context: this action runs pre-tenant (the
        # around_action saw no @current_tenant), but the audit write is a
        # tenant-owned INSERT like any other.
        with_tenant(user.tenant) do
          Audit.record(actor: user, action: "login.succeeded", metadata: { second_factor: "none" })
        end
        redirect_to after_authentication_url
      else
        redirect_to new_session_path, alert: "Try another email address or password."
      end
    end

    def destroy
      terminate_session
      redirect_to new_session_path, status: :see_other
    end
  end
end
