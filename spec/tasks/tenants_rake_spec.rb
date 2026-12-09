require "rails_helper"
require "rake"

# The operator's interface to TenantBootstrap: it prints the one-time link to
# the terminal (it reaches the clinic by hand until Step 6 emails it) and
# refuses bad input with a readable message instead of a backtrace.
RSpec.describe "tenants:bootstrap" do
  before(:all) { Rails.application.load_tasks if Rake::Task.tasks.empty? }

  def run_task(*args)
    task = Rake::Task["tenants:bootstrap"]
    task.reenable
    task.invoke(*args)
  end

  it "creates the clinic and prints its admin's invitation link" do
    expect { run_task("clinic-c", "Clinic C", "owner@clinic-c.test") }
      .to output(%r{Created tenant clinic-c .*owner@clinic-c\.test.*\n.*http://app\.lvh\.me/invitations/[^/\s]+/edit}m)
      .to_stdout
    expect(Tenant.find_by(subdomain: "clinic-c")).to be_present
  end

  it "refuses a reserved subdomain with a message, not a backtrace" do
    expect { run_task("app", "Clinic App", "owner@clinic-app.test") }
      .to raise_error(SystemExit)
      .and output(/Bootstrap refused: .*Subdomain is reserved/).to_stderr
  end

  it "refuses an address already used at another clinic" do
    as_tenant(tenants(:clinic_a)) { create(:user, email_address: "shared@example.com") }

    expect { run_task("clinic-c", "Clinic C", "shared@example.com") }
      .to raise_error(SystemExit)
      .and output(/Bootstrap refused: shared@example\.com already has a staff account/).to_stderr
  end
end
