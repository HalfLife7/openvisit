FactoryBot.define do
  # No tenant/patient/location default — caller passes all three; patient and
  # location must belong to the SAME tenant and only the caller knows which.
  # Times staggered like :reservation so two factory rows never collide.
  factory :appointment do
    sequence(:starts_at) { |n| Time.utc(2026, 8, 3, 8) + n.hours }
    ends_at { starts_at + 30.minutes }
    status { "booked" }
    source { "staff" }
  end
end
