module Staff
  # Show-once display and regeneration of recovery codes (guide 7.3).
  # The admin 2FA-reset lives in TwoFactorResetsController (Step 8 — it
  # writes an audit record on every use).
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
