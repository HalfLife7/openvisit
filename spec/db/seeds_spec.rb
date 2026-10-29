require "rails_helper"

# db:prepare loads db/seeds.rb whenever it initializes a database, deployed
# environments included (Phase 2 Step 1). Outside development the seeds must
# create nothing: deployed clinics come only from tenants:bootstrap.
RSpec.describe "db/seeds.rb" do
  def load_seeds = load(Rails.root.join("db/seeds.rb"))

  # tenants and users carry no RLS (platform table / the users exemption);
  # locations do, so they are counted clinic by clinic under both layers.
  def footprint
    tenants = Tenant.order(:id).to_a
    { tenants: tenants.map(&:subdomain),
      users: ActsAsTenant.without_tenant { User.count },
      locations: tenants.sum { |tenant| as_tenant(tenant) { Location.count } } }
  end

  it "adds nothing to existing clinics" do
    expect { load_seeds }.not_to change { footprint }
  end

  # What db:prepare's seed load sees on a fresh deployed database.
  it "creates no clinics in an empty database" do
    Tenant.delete_all

    expect { load_seeds }.not_to change { Tenant.count }.from(0)
  end
end
