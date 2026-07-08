module Staff
  # TOTP enrollment (guide 7.2): show a fresh secret as a QR code, confirm
  # one valid code, and only then persist the credential and flip
  # otp_required. Runs authenticated, under full tenant context.
  class TotpEnrollmentsController < BaseController
    skip_before_action :require_totp_enrollment
    before_action :redirect_if_enrolled

    def new
      # The unconfirmed secret lives only in the session until a code
      # proves the authenticator actually has it.
      session[:pending_totp_secret] ||= ROTP::Base32.random
      provisioning_uri = ROTP::TOTP.new(session[:pending_totp_secret], issuer: TotpCredential::ISSUER)
        .provisioning_uri(Current.user.email_address)
      # Base64 data URI in an <img>, never inline SVG: an <img> context
      # cannot execute scripts, so nothing here rides into the page raw.
      qr_svg = RQRCode::QRCode.new(provisioning_uri).as_svg(module_size: 4)
      @qr_data_uri = "data:image/svg+xml;base64,#{Base64.strict_encode64(qr_svg)}"
      @secret = session[:pending_totp_secret]
    end

    def create
      secret = session[:pending_totp_secret]
      return redirect_to new_totp_enrollment_path, alert: "Enrollment expired — scan again." unless secret

      if ROTP::TOTP.new(secret, issuer: TotpCredential::ISSUER).verify(params[:otp_code].to_s.strip, drift_behind: 30)
        Current.user.create_totp_credential!(secret:)
        Current.user.update!(otp_required: true)
        session.delete(:pending_totp_secret)
        # Plaintext codes ride the flash (encrypted cookie) through exactly
        # one redirect to the show-once page; only digests are persisted.
        flash[:recovery_codes] = RecoveryCode.generate_set_for(Current.user)
        redirect_to recovery_codes_path, notice: "Two-factor authentication is on."
      else
        redirect_to new_totp_enrollment_path, alert: "That code didn't match. Try again."
      end
    end

    private

    def redirect_if_enrolled
      redirect_to staff_root_path if Current.user.otp_required?
    end
  end
end
