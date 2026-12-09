# Creates a clinic (tenant) and its first admin: the sanctioned replacement
# for the hand-typed console session Phase 1's exit used (Phase 2 Step 1).
# The admin gets the normal one-time invitation link: password, then TOTP
# enrollment on first sign-in. Nothing here ever handles a password.
class TenantBootstrap
  Result = Data.define(:tenant, :admin, :invitation_url)
  class Error < StandardError; end

  def self.call(subdomain:, name:, admin_email:)
    email = admin_email.to_s.strip.downcase
    # Staff sign-in is authenticate_by ACROSS tenants (users is the RLS
    # exemption), so an address already used at another clinic would make
    # sign-in ambiguous. Pre-tenant read of the exempt table: sanctioned.
    if ActsAsTenant.without_tenant { User.exists?(email_address: email) }
      raise Error, "#{email} already has a staff account at another clinic; use a distinct address"
    end

    tenant = admin = nil
    ActiveRecord::Base.transaction do
      tenant = Tenant.create!(subdomain:, name:)
      # Both tenant layers, exactly like ApplicationController#with_tenant:
      # audit_entries is RLS'd with FORCE.
      ActiveRecord::Base.connection.exec_query(
        "SELECT set_config('app.current_tenant', $1, true)", "SQL", [ tenant.id.to_s ]
      )
      ActsAsTenant.with_tenant(tenant) do
        admin = User.create!(email_address: email, role: "admin",
                             password: SecureRandom.base58(32), invited_at: Time.current)
        Audit.record(actor: Audit::SYSTEM, action: "tenant.bootstrapped", subject: tenant)
        Audit.record(actor: Audit::SYSTEM, action: "user.invited", subject: admin,
                     metadata: { role: "admin" })
      end
    end

    url = Rails.application.routes.url_helpers.edit_invitation_url(
      token: admin.generate_token_for(:invitation), **ActionMailer::Base.default_url_options
    )
    Result.new(tenant:, admin:, invitation_url: url)
  end
end
