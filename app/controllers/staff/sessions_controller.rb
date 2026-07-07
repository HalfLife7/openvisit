module Staff
  class SessionsController < BaseController
    allow_unauthenticated_access only: %i[ new create ]
    rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: "Try again later." }

    def new
    end

    def create
      # Pre-tenant lookup — login is what determines the tenant, so this is
      # a sanctioned without_tenant site (users is un-RLS'd by design).
      # NOTE: email is unique per tenant, not globally; authenticate_by finds
      # one candidate. Same-person-at-two-clinics lands with the in-app
      # clinic switcher (plan §4) — not a Phase 0 concern.
      user = ActsAsTenant.without_tenant do
        User.authenticate_by(params.permit(:email_address, :password))
      end

      if user
        start_new_session_for user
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
