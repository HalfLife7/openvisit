require "rails_helper"

# Probe jobs for checklist item 7 — defined here because they exist only
# to be tested; real jobs live in app/jobs and include TenantScopedJob.

class TenantScopedProbeJob < ApplicationJob
  include TenantScopedJob

  # Read back by the spec after perform_now (same process). Ids, not
  # contents: patient fields are ciphertext at the SQL layer.
  class_attribute :orm_ids, :raw_ids

  def perform(_tenant_id)
    self.class.orm_ids = Patient.ids
    # Raw SQL sidesteps acts_as_tenant — only reaches the right rows if
    # the concern also did set_config for RLS.
    self.class.raw_ids =
      ActiveRecord::Base.connection.select_values("SELECT id FROM patients")
  end
end

class ForgetfulProbeJob < ApplicationJob
  # Deliberately no TenantScopedJob — touching tenant data must blow up.
  def perform
    Patient.count
  end
end

RSpec.describe "Job isolation", type: :model do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }
  let!(:patient_a) { create_patient!(clinic_a) }
  let!(:patient_b) { create_patient!(clinic_b) }

  before do
    TenantScopedProbeJob.orm_ids = TenantScopedProbeJob.raw_ids = nil
  end

  # 7a. A TenantScopedJob performs correctly, scoped to its tenant at both layers.
  it "scopes a TenantScopedJob to its tenant's data, through ORM and raw SQL" do
    TenantScopedProbeJob.perform_now(clinic_a.id)

    expect(TenantScopedProbeJob.orm_ids).to eq([ patient_a.id ])
    expect(TenantScopedProbeJob.raw_ids).to eq([ patient_a.id ])
  end

  # 7b. A tenant-touching job WITHOUT the concern raises — require_tenant is the net.
  it "raises when a tenant-touching job forgets TenantScopedJob" do
    expect { ForgetfulProbeJob.perform_now }
      .to raise_error(ActsAsTenant::Errors::NoTenantSet)
  end
end
