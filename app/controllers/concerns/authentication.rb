module Authentication
  extend ActiveSupport::Concern

  included do
    before_action :require_authentication
    helper_method :authenticated?
  end

  class_methods do
    def allow_unauthenticated_access(**options)
      skip_before_action :require_authentication, **options
    end
  end

  private
    def authenticated?
      resume_session
    end

    def require_authentication
      resume_session || request_authentication
    end

    def resume_session
      Current.session ||= find_session_by_cookie
      terminate_expired_session
      terminate_deactivated_session
      Current.session
    end

    # Guide 8.2: a found-but-expired session is destroyed and treated as
    # absent (the caller then routes to login). A live one is touched to
    # advance the idle clock — throttled so busy navigation isn't a write
    # per request. The TOTP-challenge pending_user_id is a Rails session
    # value, not a Session row; it dies with reset_session already.
    def terminate_expired_session
      return unless Current.session
      if Current.session.expired?
        terminate_session
        Current.session = nil
      elsif Current.session.updated_at < 1.minute.ago
        Current.session.touch
      end
    end

    # Deactivation destroys the target's sessions, but a session that
    # survived (race, bug) must not keep working — belt and suspenders.
    def terminate_deactivated_session
      return unless Current.session
      # Pre-tenant read of the exempt users table — a sanctioned
      # without_tenant site, same as login.
      return if ActsAsTenant.without_tenant { Current.session.user.active? }
      terminate_session
      Current.session = nil
    end

    def find_session_by_cookie
      Session.find_by(id: cookies.signed[:session_id]) if cookies.signed[:session_id]
    end

    def request_authentication
      session[:return_to_after_authenticating] = request.url
      redirect_to new_session_path
    end

    def after_authentication_url
      session.delete(:return_to_after_authenticating) || staff_root_url
    end

    def start_new_session_for(user)
      user.sessions.create!(user_agent: request.user_agent, ip_address: request.remote_ip).tap do |session|
        Current.session = session
        cookies.signed.permanent[:session_id] = { value: session.id, httponly: true, same_site: :lax }
      end
    end

    def terminate_session
      Current.session.destroy
      cookies.delete(:session_id)
    end
end
