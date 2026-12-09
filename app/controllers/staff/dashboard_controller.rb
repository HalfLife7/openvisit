module Staff
  class DashboardController < BaseController
    # A plain landing stub — runs under both tenant layers (set from the
    # session user by BaseController). Tenant data lives behind the nav;
    # the dashboard itself renders none, beyond whether the clinic still
    # needs setting up (Phase 2 Step 1).
    def show
      @setup = ClinicSetup.new
    end
  end
end
