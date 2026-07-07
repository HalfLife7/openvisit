FactoryBot.define do
  # No tenant default — deliberately. A factory that conjures its own Tenant
  # is the test-suite equivalent of an unscoped query: records would cross
  # into a tenant no test ever named. Callers pass tenant: explicitly or run
  # inside ActsAsTenant.with_tenant (the isolation suite asserts that
  # create(:note) with neither RAISES). Keep this factory flat: no
  # association chains that create other tenants' records as a side effect.
  factory :note do
    sequence(:content) { |n| "note #{n}" }
  end
end
