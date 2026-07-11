module Staff
  # Admin-only staff management (guide 1.5–1.7): list, invite via one-time
  # link, deactivate/reactivate — and the home of the Phase 0 2FA-reset
  # button. Every lookup is tenant-scoped; an id from another tenant 404s.
  class UsersController < BaseController
    before_action :require_admin
    before_action :set_user, only: %i[ deactivate reactivate regenerate_invitation ]

    def index
      @users = User.order(:email_address)
    end

    def new
      @user = User.new
    end

    def create
      @user = User.new(user_params)
      # Unusable until the invitee sets their own — the invitation link is
      # the only way in.
      @user.password = SecureRandom.base58(32)
      @user.invited_at = Time.current

      if @user.save
        # role is metadata on purpose: it captures the role AT INVITE TIME,
        # which a later read through the subject cannot. The subject columns
        # already carry who — no id duplication in metadata.
        Audit.record(actor: Current.user, action: "user.invited",
          subject: @user, metadata: { role: @user.role })
        show_invitation_link_for @user
      else
        render :new, status: :unprocessable_entity
      end
    end

    def deactivate
      # An admin must not deactivate themselves — a tenant with zero active
      # admins is bricked.
      if @user == Current.user
        return redirect_to users_path, alert: "You can't deactivate your own account."
      end

      @user.update!(deactivated_at: Time.current)
      # Takes effect immediately; resume_session also refuses stragglers.
      @user.sessions.destroy_all
      Audit.record(actor: Current.user, action: "user.deactivated", subject: @user)
      redirect_to users_path, notice: "#{@user.email_address} was deactivated."
    end

    def reactivate
      @user.update!(deactivated_at: nil)
      Audit.record(actor: Current.user, action: "user.reactivated", subject: @user)
      redirect_to users_path, notice: "#{@user.email_address} was reactivated."
    end

    def regenerate_invitation
      # Never for an accepted account: a fresh invitation token would be a
      # sign-in link for a live user. invitation_pending? is the gate.
      unless @user.invitation_pending?
        return redirect_to users_path, alert: "That account has already accepted its invitation."
      end

      # Deactivation closes every way in — a deactivated invitee's link
      # already 404s, so minting a fresh one would be a dead end.
      unless @user.active?
        return redirect_to users_path, alert: "Reactivate the account before regenerating its invitation."
      end

      # Regeneration is for a LOST link — one that may be in the wrong
      # hands. The token derives from the password salt, so rotating the
      # (still unusable) placeholder password revokes every prior link.
      @user.update!(password: SecureRandom.base58(32))

      Audit.record(actor: Current.user, action: "user.invited",
        subject: @user, metadata: { role: @user.role, regenerated: true })
      show_invitation_link_for @user
    end

    private

    def set_user
      @user = User.find(params[:id])
    end

    def user_params
      params.expect(user: %i[ email_address role ])
    end

    # The URL is shown exactly once (a POST response — a refresh cannot
    # re-render it); regeneration is the recovery path for a lost link.
    def show_invitation_link_for(user)
      @invitation_url = edit_invitation_url(token: user.generate_token_for(:invitation))
      render :invitation
    end
  end
end
