FactoryBot.define do
  # No tenant/resource default — callers pass both. Default times are
  # staggered a full hour apart with 30-minute durations so two factory rows
  # on the SAME resource never collide by accident; overlap specs always
  # pass explicit times.
  factory :reservation do
    sequence(:starts_at) { |n| Time.utc(2026, 8, 3, 8) + n.hours }
    ends_at { starts_at + 30.minutes }
    status { "booked" }
  end
end
