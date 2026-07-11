module Staff
  # Invitation acceptance: the one-time link lets the invitee set a password,
  # then funnels them through normal sign-in (which corrals them into TOTP
  # enrollment). Never auto-signs-in — password login + TOTP is the one
  # funnel. Runs pre-tenant on the app. surface, modeled on PasswordsController.
  class InvitationsController < BaseController
    allow_unauthenticated_access
    skip_before_action :require_totp_enrollment
    before_action :set_user_by_token

    def edit
    end

    def update
      # A blank password would "succeed" without changing the digest
      # (has_secure_password ignores blank) and strand the account on its
      # random unusable password — refuse it before it reaches the model.
      if params[:password].blank?
        return redirect_to edit_invitation_path(params[:token]), alert: "Enter a password."
      end

      # One transaction (with_tenant opens one): the acceptance and its
      # audit fact commit together, matching the atomicity the admin
      # actions get from the around_action. Actor = the accepting user.
      accepted = with_tenant(@user.tenant) do
        if @user.update(params.permit(:password, :password_confirmation)
                              .merge(invitation_accepted_at: Time.current))
          Audit.record(actor: @user, action: "user.invitation_accepted")
          true
        end
      end

      if accepted
        redirect_to new_session_path, notice: "Password set — sign in with your new password."
      else
        redirect_to edit_invitation_path(params[:token]), alert: @user.errors.full_messages.to_sentence
      end
    end

    private

    def set_user_by_token
      # Pre-tenant lookup by signed token — sanctioned without_tenant site.
      # Bad, expired, already-spent (the salt rotated with the password),
      # and deactivated-invitee tokens all 404: deactivation closes every
      # way in, and the link is not a probe for account state.
      @user = ActsAsTenant.without_tenant do
        User.find_by_token_for(:invitation, params[:token])
      end
      raise ActiveRecord::RecordNotFound unless @user&.active?
    end
  end
end
