FactoryBot.define do
  # No tenant default — same discipline as :patient and :user. Callers pass
  # tenant: explicitly or run inside ActsAsTenant.with_tenant; a factory
  # that conjures its own Tenant is an unscoped query in disguise.
  factory :location do
    sequence(:name) { |n| "Location #{n}" }
    time_zone { "America/Toronto" }
  end
end
