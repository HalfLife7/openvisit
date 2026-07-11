FactoryBot.define do
  # No tenant default — same discipline as :user and :location. Callers pass
  # tenant: or run inside as_tenant; a patient must never silently land in a
  # tenant no test named.
  factory :patient do
    sequence(:first_name) { |n| "Pat#{n}" }
    sequence(:last_name)  { |n| "Doe#{n}" }
    sequence(:email)      { |n| "patient#{n}@example.com" }
  end
end
