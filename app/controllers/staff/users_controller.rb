module Staff
  # Admin-only staff management (guide 1.5–1.7): list, invite via one-time
  # link, deactivate/reactivate — and the home of the Phase 0 2FA-reset
  # button. Every lookup is tenant-scoped; an id from another tenant 404s.
  class UsersController < BaseController
    before_action :require_admin
    before_action :set_user, only: %i[ deactivate reactivate regenerate_invitation remove_bookable ]

    def index
      @users = User.order(:email_address)
      @resources_by_user = Resource.where.not(user_id: nil).index_by(&:user_id)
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

      # One act (guide 8.7 decision): "this person no longer works here" also
      # takes their resource off the booking form. Atomic with the session
      # destroy via the surrounding with_tenant_transaction around_action.
      # Reactivation does NOT undo this — the admin re-grants bookability
      # explicitly, so an already-off-roster resource keeps its timestamp.
      @user.update!(deactivated_at: Time.current)
      if (resource = @user.resource) && resource.deactivated_at.nil?
        resource.update!(deactivated_at: Time.current)
      end
      # Takes effect immediately; resume_session also refuses stragglers.
      @user.sessions.destroy_all
      Audit.record(actor: Current.user, action: "user.deactivated", subject: @user)

      # Future appointments are KEPT, never auto-cancelled — they are the
      # rebooking work list, and the flash is where staff learns it exists.
      notice = "#{@user.email_address} was deactivated."
      count = future_appointments_needing_attention(@user)
      if count.positive?
        notice += " #{count} future #{count == 1 ? "appointment needs" : "appointments need"} attention."
      end
      redirect_to users_path, notice:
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

    # Bookable = having an active practitioner resource (plan §6), toggled
    # here, never edited as its own CRUD surface. Resources are not patient
    # data — no Audit.record, same convention as services.
    def make_bookable
      # Same eligibility as service overrides: active admin + practitioner
      # (booking_candidates); out-of-scope ids 404 like foreign ones.
      user = User.booking_candidates.find(params[:id])

      if (resource = Resource.find_by(user:))
        # The row survives deactivation — reservations will reference it —
        # so re-enabling clears the flag on the SAME row (the partial unique
        # index forbids a second one anyway).
        resource.update!(deactivated_at: nil)
      else
        Resource.create!(kind: "practitioner", user:)
      end
      redirect_to users_path, notice: "#{user.email_address} is bookable."
    end

    # Plain tenant-scoped find, NOT booking_candidates: removing bookability
    # from a since-deactivated user is cleanup and must stay possible.
    def remove_bookable
      resource = Resource.find_by(user: @user)
      unless resource
        return redirect_to users_path, alert: "#{@user.email_address} is not bookable."
      end

      resource.update!(deactivated_at: Time.current)
      redirect_to users_path, notice: "#{@user.email_address} was removed from booking."
    end

    private

    def set_user
      @user = User.find(params[:id])
    end

    # Distinct appointments (not reservations) — that's the unit staff
    # rebooks. Same encumbrance predicate as User.encumbered.
    def future_appointments_needing_attention(user)
      return 0 unless user.resource
      user.resource.reservations
          .where.not(status: "cancelled")
          .where(ends_at: Time.current..)
          .distinct.count(:appointment_id)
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
