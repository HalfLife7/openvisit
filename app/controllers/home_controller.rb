class HomeController < ApplicationController
  def index
    # Tenant-scoped at both layers by ApplicationController's around_action;
    # without a tenant (apex, app.) there is no tenant data to show — and
    # Note.all would rightly raise (require_tenant).
    @notes = Note.all if @current_tenant
  end
end
