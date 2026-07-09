module Staff
  # Admin-initiated 2FA reset (guide 7.3, deferred to Step 8 because every
  # use MUST be audited — this is the social-engineering surface). Wipes the
  # target's TOTP credential and recovery codes and terminates their
  # sessions; require_totp_enrollment corrals them into re-enrollment at
  # next sign-in. No UI yet — the staff user list arrives with Phase 1.
  class TwoFactorResetsController < BaseController
    before_action :require_admin

    def create
      # Tenant-scoped find: an id from another tenant is a 404, same as
      # not existing.
      user = User.find(params[:user_id])
      reset_two_factor(user)
      Audit.record(actor: Current.user, action: "two_factor.admin_reset", subject: user)
      redirect_to staff_root_path,
        notice: "Two-factor authentication was reset for #{user.email_address}. They'll re-enroll at next sign-in."
    end

    private

    def require_admin
      head :forbidden unless Current.user.admin?
    end

    def reset_two_factor(user)
      user.totp_credential&.destroy!
      user.recovery_codes.delete_all
      user.update!(otp_required: false)
      user.sessions.destroy_all
    end
  end
end
