# /up: boots, reaches the database, and is connected as a login that RLS
# binds. Used by kamal-proxy during deploys and by the uptime monitor.
# Inherits ActionController::Base, not ApplicationController: allow_browser
# would turn away kamal-proxy's and the monitor's non-browser user agents.
class HealthController < ActionController::Base
  def show
    problems = DatabaseRoleCheck.problems
    if problems.empty?
      render plain: "ok"
    else
      Rails.logger.error("[health] unsafe database role: #{problems.join(", ")}")
      render plain: "unsafe database role", status: :service_unavailable
    end
  rescue ActiveRecord::ActiveRecordError
    render plain: "database unavailable", status: :service_unavailable
  end
end
