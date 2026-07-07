FactoryBot.define do
  # No user/tenant defaults — callers pass user: and run under tenant
  # context (this table is RLS'd; creating it exercises the boundary).
  factory :totp_credential do
    secret { ROTP::Base32.random }
  end
end
