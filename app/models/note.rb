# Scratch model proving tenant scoping end-to-end (Step 4); becomes the
# RLS guinea pig in Step 5, the subject of the isolation tests in Step 6,
# and the deterministic-encryption proof in Step 8.
class Note < ApplicationRecord
  acts_as_tenant(:tenant)

  # deterministic = same plaintext, same ciphertext — queryable with
  # where(). The scratch stand-in for Phase 1's patients.email.
  encrypts :lookup_email, deterministic: true
end
