class HomeController < PublicController
  # Tenant-scoped at both layers by PublicController's around_action. The
  # public page renders the tenant's name only — no tenant-owned data
  # (the request-isolation surface is the staff patients roster).
  def index
  end
end
