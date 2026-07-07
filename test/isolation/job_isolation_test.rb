require "test_helper"

# Probe jobs for checklist item 7 — defined here because they exist only
# to be tested; real jobs live in app/jobs and include TenantScopedJob.

class TenantScopedProbeJob < ApplicationJob
  include TenantScopedJob

  # Read back by the test after perform_now (same process).
  class_attribute :orm_contents, :raw_contents

  def perform(_tenant_id)
    self.class.orm_contents = Note.pluck(:content)
    # Raw SQL sidesteps acts_as_tenant — only reaches the right rows if
    # the concern also did set_config for RLS.
    self.class.raw_contents =
      ActiveRecord::Base.connection.select_values("SELECT content FROM notes")
  end
end

class ForgetfulProbeJob < ApplicationJob
  # Deliberately no TenantScopedJob — touching tenant data must blow up.
  def perform
    Note.count
  end
end

class JobIsolationTest < ActiveSupport::TestCase
  setup do
    @a = tenants(:clinic_a)
    @b = tenants(:clinic_b)
    create_note!(@a, content: "alpha-job-note")
    create_note!(@b, content: "bravo-job-note")
    TenantScopedProbeJob.orm_contents = TenantScopedProbeJob.raw_contents = nil
  end

  # 7a. A TenantScopedJob performs correctly, scoped to its tenant at both layers.
  test "a TenantScopedJob sees only its tenant's data, through ORM and raw SQL" do
    TenantScopedProbeJob.perform_now(@a.id)

    assert_equal [ "alpha-job-note" ], TenantScopedProbeJob.orm_contents
    assert_equal [ "alpha-job-note" ], TenantScopedProbeJob.raw_contents
  end

  # 7b. A tenant-touching job WITHOUT the concern raises — require_tenant is the net.
  test "a tenant-touching job without TenantScopedJob raises" do
    assert_raises(ActsAsTenant::Errors::NoTenantSet) { ForgetfulProbeJob.perform_now }
  end
end
