module Staff
  class DashboardController < BaseController
    def show
      # Runs under both tenant layers (set from the session user by
      # BaseController) — proves the staff surface is tenant-scoped.
      @notes = Note.all
    end
  end
end
