FactoryBot.define do
  # No tenant default, and no user/service defaults either — an override row
  # ties two tenant-owned rows together, so the caller must build all three
  # under the same named tenant. Both override columns stay nil by default:
  # nil means "inherit the service default".
  factory :practitioner_service
end
