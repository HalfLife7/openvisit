FactoryBot.define do
  # No tenant default — same discipline as :note. Callers pass tenant: or
  # run inside ActsAsTenant.with_tenant; users must never silently land in
  # a tenant no test named.
  factory :user do
    sequence(:email_address) { |n| "staff#{n}@example.com" }
    password { "correct-horse-battery" }
    role { "reception" }
  end
end
