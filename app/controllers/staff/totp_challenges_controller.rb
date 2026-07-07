module Staff
  # Second step of login: a pending (password-verified, NOT authenticated)
  # user proves possession of their TOTP device. The pending user's tenant
  # is known here, so the RLS'd totp_credentials read runs under full
  # tenant context — this is what lets the secret live behind fail-closed
  # RLS even though login starts tenant-less.
  class TotpChallengesController < BaseController
    allow_unauthenticated_access
    rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_totp_challenge_path, alert: "Try again later." }

    def new
      redirect_to new_session_path unless pending_user
    end

    def create
      user = pending_user
      return redirect_to new_session_path, alert: "Please sign in first." unless user

      if with_tenant(user.tenant) { second_factor_valid?(user, params[:otp_code]) }
        session.delete(:pending_user_id)
        start_new_session_for user
        redirect_to after_authentication_url
      else
        redirect_to new_totp_challenge_path, alert: "That code didn't work. Try again."
      end
    end

    private

    def pending_user
      return nil unless session[:pending_user_id]
      # Pre-tenant read of the un-RLS'd users table — sanctioned site.
      ActsAsTenant.without_tenant { User.find_by(id: session[:pending_user_id]) }
    end

    def second_factor_valid?(user, code)
      user.totp_credential.present? && user.totp_credential.verify(code)
    end
  end
end
