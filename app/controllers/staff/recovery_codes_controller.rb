module Staff
  # Show-once display and regeneration of recovery codes (guide 7.3).
  # NOTE: the admin 2FA-reset path is deliberately deferred to Step 8 — it
  # must write an audit record, and the audit table doesn't exist yet.
  class RecoveryCodesController < BaseController
    def show
      # Fresh plaintext codes exist only in the flash of the redirect that
      # follows generation; a reload shows only the remaining count.
      @fresh_codes = flash[:recovery_codes]
      @codes_left = Current.user.recovery_codes.unused.count
    end

    def create
      flash[:recovery_codes] = RecoveryCode.generate_set_for(Current.user)
      redirect_to recovery_codes_path, notice: "New recovery codes generated — the old set no longer works."
    end
  end
end
