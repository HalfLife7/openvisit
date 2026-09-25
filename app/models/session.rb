class Session < ApplicationRecord
  belongs_to :user

  # Decision record (guide 8.2): 30 min idle / 12 h absolute. updated_at IS
  # the idle clock — resume_session touches it (throttled) on activity.
  IDLE_TIMEOUT     = 30.minutes
  ABSOLUTE_TIMEOUT = 12.hours

  def expired? = updated_at < IDLE_TIMEOUT.ago || created_at < ABSOLUTE_TIMEOUT.ago
end
