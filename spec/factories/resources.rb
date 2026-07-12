FactoryBot.define do
  # No tenant default — same discipline as every tenant-owned factory. No
  # user default either: a practitioner resource's user must belong to the
  # SAME tenant, and only the caller knows which one that is.
  factory :resource do
    kind { "practitioner" }
  end
end
