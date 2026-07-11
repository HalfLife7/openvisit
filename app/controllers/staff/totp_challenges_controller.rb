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

      outcome = with_tenant(user.tenant) { verify_second_factor(user, params[:otp_code]) }
      if outcome
        session.delete(:pending_user_id)
        start_new_session_for user
        with_tenant(user.tenant) { record_login_audit(user, outcome) }
        if outcome[:codes_left] && outcome[:codes_left] <= RecoveryCode::LOW_CODES_THRESHOLD
          flash[:alert] = "Only #{outcome[:codes_left]} recovery codes left — regenerate them soon."
        end
        redirect_to after_authentication_url
      else
        with_tenant(user.tenant) { Audit.record(actor: user, action: "login.failed_totp") }
        redirect_to new_totp_challenge_path, alert: "That code didn't work. Try again."
      end
    end

    private

    def pending_user
      return nil unless session[:pending_user_id]
      # Pre-tenant read of the un-RLS'd users table — sanctioned site.
      user = ActsAsTenant.without_tenant { User.find_by(id: session[:pending_user_id]) }
      # Deactivated mid-login (password verified, second factor not yet):
      # the login ends here — same enforcement as sign-in and resumption,
      # and no session or login.succeeded entry for a deactivated account.
      user if user&.active?
    end

    # A recovery code is accepted as the second factor (guide 7.3).
    # Returns a truthy outcome hash on success, nil on failure.
    def verify_second_factor(user, code)
      if user.totp_credential&.verify(code)
        { second_factor: "totp" }
      elsif RecoveryCode.redeem(user, code)
        { second_factor: "recovery_code", codes_left: user.recovery_codes.unused.count }
      end
    end

    def record_login_audit(user, outcome)
      Audit.record(actor: user, action: "login.succeeded",
        metadata: { second_factor: outcome[:second_factor] })
      if outcome[:second_factor] == "recovery_code"
        Audit.record(actor: user, action: "recovery_code.used",
          metadata: { codes_left: outcome[:codes_left] })
      end
    end
  end
end
