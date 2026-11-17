require "rails_helper"

# Staff management (Phase 1 Step 1): deactivation, invitations, and the
# admin-only users surface.
RSpec.describe "Staff user management", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def audit_entries(action)
    as_tenant(clinic_a) { AuditEntry.where(action:).order(:id).to_a }
  end

  describe "deactivation enforcement" do
    let!(:user) do
      as_tenant(clinic_a) do
        create(:user, email_address: "staff@clinic-a.test", password: "pw-123456789")
      end
    end

    it "rejects a deactivated user's sign-in with the same generic alert as a wrong password" do
      as_tenant(clinic_a) { user.update!(deactivated_at: Time.current) }

      sign_in "staff@clinic-a.test", "pw-123456789"
      expect(response.headers["Location"]).to end_with("/session/new")
      expect(flash[:alert]).to eq("Try another email address or password."),
        "the alert must not leak that the account is deactivated"

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a deactivated account must not reach the staff surface"
    end

    it "terminates a live session the moment its user is deactivated" do
      sign_in "staff@clinic-a.test", "pw-123456789"

      # Deactivate mid-session, keeping the session row alive on purpose —
      # resume_session itself must refuse it (belt and suspenders with
      # deactivation destroying sessions).
      as_tenant(clinic_a) { user.update!(deactivated_at: Time.current) }
      expect(as_tenant(clinic_a) { user.sessions.count }).to eq(1)

      get "/"
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a surviving session for a deactivated user must not keep working"
      expect(as_tenant(clinic_a) { user.sessions.count }).to eq(0),
        "the refused session must be destroyed, not just ignored"
    end

    it "refuses the second factor for a user deactivated between the two login steps" do
      enrolled = as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "enrolled@clinic-a.test", password: "pw-123456789")
      end
      secret = as_tenant(clinic_a) { enrolled.totp_credential.secret }

      sign_in "enrolled@clinic-a.test", "pw-123456789"
      expect(response.headers["Location"]).to end_with("/totp_challenge/new")

      # Deactivated while the TOTP prompt is on screen.
      as_tenant(clinic_a) { enrolled.update!(deactivated_at: Time.current) }

      post "/totp_challenge", params: { otp_code: ROTP::TOTP.new(secret).now }
      expect(response.headers["Location"]).to end_with("/session/new"),
        "a valid code must not finish a deactivated account's login"
      expect(as_tenant(clinic_a) { enrolled.sessions.count }).to eq(0),
        "no session may be created for a deactivated account"
      expect(audit_entries("login.succeeded")).to be_empty,
        "a refused login must not record login.succeeded"
    end
  end

  describe "authorization" do
    it "redirects practitioner and reception away from the users surface" do
      %w[practitioner reception].each do |role|
        sign_in_as role

        get "/users"
        expect(response).to redirect_to("http://app.openvisit.ca/"),
          "#{role} must be turned away by require_admin"
        follow_redirect!
        expect(response.body).to include("Not authorized.")

        delete "/session"
      end
    end
  end

  describe "the staff list" do
    before { sign_in_as "admin" }

    it "lists only the current tenant's users" do
      as_tenant(clinic_a) { create(:user, email_address: "alpha-only@clinic-a.test") }
      as_tenant(clinic_b) { create(:user, email_address: "bravo-only@clinic-b.test") }

      get "/users"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("alpha-only@clinic-a.test")
      expect(response.body).not_to include("bravo-only@clinic-b.test"),
        "a staff list must never show another tenant's users"
    end
  end

  describe "inviting a user" do
    before { sign_in_as "admin" }

    def invite(email_address: "invitee@clinic-a.test", role: "reception")
      post "/users", params: { user: { email_address:, role: } }
    end

    def invitation_path_from(body)
      url = Nokogiri::HTML(body).at_css("#invitation-url").text
      expect(url).to include("/invitations/")
      URI.parse(url).path
    end

    it "creates the user and shows the invitation link exactly once, audited" do
      invite
      expect(response).to have_http_status(:ok)
      path = invitation_path_from(response.body)

      invitee = as_tenant(clinic_a) { User.find_by!(email_address: "invitee@clinic-a.test") }
      expect(invitee.invitation_pending?).to be(true)

      entry = audit_entries("user.invited").sole
      expect(entry.subject_id).to eq(invitee.id)
      expect(entry.metadata).to eq("role" => "reception")

      # The link works for the invitee (fresh, unauthenticated context).
      delete "/session"
      get path
      expect(response).to have_http_status(:ok)
    end

    it "re-renders the form on a duplicate email" do
      as_tenant(clinic_a) { create(:user, email_address: "invitee@clinic-a.test") }
      expect { invite }.not_to change { as_tenant(clinic_a) { User.count } }
      expect(response).to have_http_status(422)
    end

    # Sign-in looks a user up by email across clinics, so an address in use
    # at another clinic must be refused here too, not only by tenants:bootstrap.
    it "re-renders the form on an email already used at another clinic" do
      as_tenant(clinic_b) { create(:user, email_address: "invitee@clinic-a.test") }
      expect { invite }.not_to change { as_tenant(clinic_a) { User.count } }
      expect(response).to have_http_status(422)
    end

    it "rejects an unknown role without creating a user" do
      invite(role: "superuser")
      expect(response).to have_http_status(422)
      expect(as_tenant(clinic_a) { User.exists?(email_address: "invitee@clinic-a.test") }).to be(false)
    end
  end

  describe "accepting an invitation" do
    let!(:admin) { sign_in_as "admin" }

    def invitation_path_for(user)
      "/invitations/#{user.generate_token_for(:invitation)}/edit"
    end

    let(:invitee) do
      post "/users", params: { user: { email_address: "invitee@clinic-a.test", role: "reception" } }
      as_tenant(clinic_a) { User.find_by!(email_address: "invitee@clinic-a.test") }
    end

    before do
      invitee
      delete "/session" # the invitee opens the link unauthenticated
    end

    it "sets the password once, audits it, and funnels into login + TOTP enrollment" do
      path = invitation_path_for(invitee)
      put path.sub("/edit", ""), params: { password: "chosen-pw-12345", password_confirmation: "chosen-pw-12345" }
      expect(response.headers["Location"]).to end_with("/session/new")

      entry = audit_entries("user.invitation_accepted").sole
      expect(entry.actor_id).to eq(invitee.id)
      expect(invitee.reload.invitation_pending?).to be(false)

      # The link is spent: the salt rotated with the password.
      get path
      expect(response).to have_http_status(:not_found)

      # Normal login corrals into TOTP enrollment — the one funnel.
      sign_in "invitee@clinic-a.test", "chosen-pw-12345"
      follow_redirect!
      expect(response.headers["Location"]).to end_with("/totp_enrollment/new")
    end

    it "does not accept a blank password" do
      token_path = invitation_path_for(invitee).sub("/edit", "")
      put token_path, params: { password: "", password_confirmation: "" }
      expect(response.headers["Location"]).to include("/invitations/"),
        "a blank password must re-prompt, not mark the invitation accepted"
      expect(flash[:alert]).to eq("Enter a password.")
      expect(invitee.reload.invitation_pending?).to be(true)
    end

    it "re-prompts with the real error on a confirmation mismatch" do
      token_path = invitation_path_for(invitee).sub("/edit", "")
      put token_path, params: { password: "chosen-pw-12345", password_confirmation: "different-pw" }
      expect(response.headers["Location"]).to include("/invitations/")
      expect(flash[:alert]).to include("Password confirmation"),
        "the alert must name the actual failure, not a canned message"
      expect(invitee.reload.invitation_pending?).to be(true)
      expect(audit_entries("user.invitation_accepted")).to be_empty
    end

    it "404s a garbage token" do
      get "/invitations/not-a-real-token/edit"
      expect(response).to have_http_status(:not_found)
    end

    it "404s an expired token" do
      path = travel_to(8.days.ago) { invitation_path_for(invitee) }
      get path
      expect(response).to have_http_status(:not_found)
    end

    it "404s the link for a deactivated invitee — deactivation closes every way in" do
      path = invitation_path_for(invitee)
      as_tenant(clinic_a) { invitee.update!(deactivated_at: Time.current) }

      get path
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "regenerating an invitation" do
    let!(:admin) { sign_in_as "admin" }

    let(:invitee) do
      post "/users", params: { user: { email_address: "invitee@clinic-a.test", role: "reception" } }
      as_tenant(clinic_a) { User.find_by!(email_address: "invitee@clinic-a.test") }
    end

    it "shows a fresh link while the invitation is pending" do
      post "/users/#{invitee.id}/regenerate_invitation"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("/invitations/")
      expect(audit_entries("user.invited").last.metadata).to include("regenerated" => true)
    end

    it "revokes the previously issued link — regeneration is for a link in unknown hands" do
      old_path = "/invitations/#{invitee.generate_token_for(:invitation)}/edit"

      post "/users/#{invitee.id}/regenerate_invitation"
      expect(response).to have_http_status(:ok)
      new_path = URI.parse(Nokogiri::HTML(response.body).at_css("#invitation-url").text).path

      get old_path
      expect(response).to have_http_status(:not_found),
        "the old link must die the moment a new one is minted"
      get new_path
      expect(response).to have_http_status(:ok)
    end

    it "refuses for a deactivated account — the fresh link would be a dead end" do
      as_tenant(clinic_a) { invitee.update!(deactivated_at: Time.current) }

      post "/users/#{invitee.id}/regenerate_invitation"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      follow_redirect!
      expect(response.body).to include("Reactivate the account")
    end

    it "refuses once the invitation was accepted — that would mint a sign-in link for a live account" do
      as_tenant(clinic_a) do
        ActsAsTenant.with_tenant(clinic_a) do
          invitee.update!(password: "chosen-pw-12345", invitation_accepted_at: Time.current)
        end
      end

      post "/users/#{invitee.id}/regenerate_invitation"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      follow_redirect!
      expect(response.body).to include("already accepted")
    end
  end

  describe "deactivate/reactivate from the staff list" do
    let!(:admin) { sign_in_as "admin" }
    let!(:target) do
      as_tenant(clinic_a) { create(:user, email_address: "target@clinic-a.test", password: "pw-123456789") }
    end

    it "deactivates, destroys the target's sessions, audits — and reactivates, audited" do
      as_tenant(clinic_a) { target.sessions.create!(user_agent: "spec", ip_address: "127.0.0.1") }

      post "/users/#{target.id}/deactivate"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      expect(target.reload.active?).to be(false)
      expect(as_tenant(clinic_a) { target.sessions.count }).to eq(0)
      expect(audit_entries("user.deactivated").sole.subject_id).to eq(target.id)

      post "/users/#{target.id}/reactivate"
      expect(target.reload.active?).to be(true)
      expect(audit_entries("user.reactivated").sole.subject_id).to eq(target.id)
    end

    it "refuses self-deactivation — a tenant with zero active admins is bricked" do
      post "/users/#{admin.id}/deactivate"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      expect(admin.reload.active?).to be(true)
      expect(audit_entries("user.deactivated")).to be_empty
    end

    it "404s a target from another tenant" do
      foreign = as_tenant(clinic_b) { create(:user, email_address: "target@clinic-b.test") }
      post "/users/#{foreign.id}/deactivate"
      expect(response).to have_http_status(:not_found)
      expect(foreign.reload.active?).to be(true)
    end
  end

  # Guide 8.7 (decision record): deactivating a user is one act — "this
  # person no longer works here" — so it also deactivates their practitioner
  # resource. Reactivation does NOT auto-restore bookability.
  describe "deactivation cascades to the practitioner resource (guide 8.7)" do
    let!(:admin) { sign_in_as "admin" }
    let!(:target) do
      as_tenant(clinic_a) do
        create(:user, email_address: "target@clinic-a.test", role: "practitioner", password: "pw-123456789")
      end
    end
    let!(:resource) { as_tenant(clinic_a) { create(:resource, tenant: clinic_a, user: target) } }

    it "deactivates the resource in the same act" do
      post "/users/#{target.id}/deactivate"
      expect(response).to redirect_to("http://app.openvisit.ca/users")
      expect(target.reload.active?).to be(false)
      expect(as_tenant(clinic_a) { resource.reload.deactivated_at }).to be_present,
        "a deactivated user's resource must not stay bookable"
    end

    it "reactivation leaves the resource deactivated — bookability is re-granted explicitly" do
      post "/users/#{target.id}/deactivate"
      post "/users/#{target.id}/reactivate"

      expect(target.reload.active?).to be(true)
      expect(as_tenant(clinic_a) { resource.reload.deactivated_at }).to be_present,
        "returning staff must not silently reappear on the booking form"
    end

    it "preserves the resource's original deactivation timestamp when it was already off the roster" do
      original = 2.days.ago.change(usec: 0)
      as_tenant(clinic_a) { resource.update!(deactivated_at: original) }

      post "/users/#{target.id}/deactivate"
      expect(as_tenant(clinic_a) { resource.reload.deactivated_at }).to eq(original)
    end

    it "reports the count of future appointments needing attention" do
      zone = ActiveSupport::TimeZone["UTC"]
      future1 = create_reservation!(clinic_a, resource:, starts_at: zone.now + 2.days, ends_at: zone.now + 2.days + 30.minutes)
      future2 = create_reservation!(clinic_a, resource:, starts_at: zone.now + 3.days, ends_at: zone.now + 3.days + 30.minutes)
      # Neither a past appointment nor a cancelled future one needs attention.
      create_reservation!(clinic_a, resource:, starts_at: zone.now - 2.days, ends_at: zone.now - 2.days + 30.minutes)
      cancelled = create_reservation!(clinic_a, resource:, starts_at: zone.now + 4.days, ends_at: zone.now + 4.days + 30.minutes)
      as_tenant(clinic_a) { cancelled.appointment.cancel! }

      post "/users/#{target.id}/deactivate"
      follow_redirect!
      expect(response.body).to include("2 future appointments need attention"),
        "the flash must surface the rebooking work list"
      expect([ future1, future2 ]).to all(be_persisted)
    end

    it "keeps future appointments booked — deactivation never auto-cancels" do
      zone = ActiveSupport::TimeZone["UTC"]
      reservation = create_reservation!(clinic_a, resource:, starts_at: zone.now + 2.days, ends_at: zone.now + 2.days + 30.minutes)

      post "/users/#{target.id}/deactivate"
      as_tenant(clinic_a) do
        expect(reservation.reload.status).to eq("booked")
        expect(reservation.appointment.reload.status).to eq("booked"),
          "auto-cancel is destructive and loses the rebooking work list"
      end
    end
  end

  describe "the 2FA-reset button's endpoint (wired in the staff list)" do
    let!(:admin) { sign_in_as "admin" }
    let!(:target) do
      as_tenant(clinic_a) do
        create(:user, :with_totp, email_address: "target@clinic-a.test", password: "pw-123456789")
      end
    end

    it "resets the target's second factor end-to-end" do
      post "/users/#{target.id}/two_factor_reset"
      expect(response).to redirect_to("http://app.openvisit.ca/")
      expect(target.reload.otp_required).to be(false)
      expect(as_tenant(clinic_a) { target.totp_credential }).to be_nil
    end
  end
end
