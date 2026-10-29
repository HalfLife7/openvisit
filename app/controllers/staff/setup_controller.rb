module Staff
  # First-run checklist (Phase 2 Step 1), open to all staff roles: a new
  # clinic's calendar and booking form send staff here instead of a 404.
  # Admins get a link to the screen that completes each item; everyone else
  # is told to ask an admin. Reads no patient data, so nothing to audit.
  class SetupController < BaseController
    def show
      @setup = ClinicSetup.new
    end
  end
end
