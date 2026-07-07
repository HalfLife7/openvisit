module ApplicationCable
  class Connection < ActionCable::Connection::Base
    identified_by :current_user

    def connect
      set_current_user || reject_unauthorized_connection
    end

    private
      def set_current_user
        if session = Session.find_by(id: cookies.signed[:session_id])
          # Pre-tenant read of the un-RLS'd users table — sanctioned site.
          self.current_user = ActsAsTenant.without_tenant { session.user }
        end
      end
  end
end
