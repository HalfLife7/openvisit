# Scratch model proving tenant scoping end-to-end (Step 4); becomes the
# RLS guinea pig in Step 5 and the subject of the isolation tests in Step 6.
class Note < ApplicationRecord
  acts_as_tenant(:tenant)
end
