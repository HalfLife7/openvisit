FactoryBot.define do
  # No tenant default — same discipline as :patient and :location. Callers
  # pass tenant: or run inside as_tenant. Booking-rule override columns stay
  # nil by default: nil means "inherit the tenant default".
  factory :service do
    sequence(:name) { |n| "Service #{n}" }
    duration_minutes { 30 }
    buffer_minutes { 0 }
    price_cents { 5_000 }
  end
end
