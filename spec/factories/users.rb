FactoryBot.define do
  # No tenant default — same discipline as :patient. Callers pass tenant: or
  # run inside ActsAsTenant.with_tenant; users must never silently land in
  # a tenant no test named.
  factory :user do
    sequence(:email_address) { |n| "staff#{n}@example.com" }
    password { "correct-horse-battery" }
    role { "reception" }

    # A user who has completed TOTP enrollment. Create under tenant context:
    # the credential row lives in an RLS'd table.
    trait :with_totp do
      otp_required { true }
      after(:create) { |user| create(:totp_credential, user:) }
    end
  end
end
