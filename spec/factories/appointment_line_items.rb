FactoryBot.define do
  # No tenant/appointment/service default — same discipline as everything
  # tenant-owned. duration/price are SNAPSHOTS: the factory sets literals,
  # never reads them off the service.
  factory :appointment_line_item do
    duration_minutes { 30 }
    price_cents { 5_000 }
    position { 0 }
  end
end
