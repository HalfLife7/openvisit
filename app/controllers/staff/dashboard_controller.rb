module Staff
  class DashboardController < BaseController
    # A plain landing stub — runs under both tenant layers (set from the
    # session user by BaseController). Tenant data lives behind the nav;
    # the dashboard itself renders none.
    def show
    end
  end
end
