# The one write path for the audit log (guide 8.1). Convention: every
# controller action that reads or writes patient data calls Audit.record —
# added as each feature is built, never retrofitted. Callers must be under
# full tenant context (both layers), like any other tenant-owned write.
# metadata carries ids and event facts only — never PHI.
module Audit
  # Non-user actor (Phase 2): operator tasks, the hold-expiry sweeper, the
  # email webhook — events no signed-in person caused. Actor vocabulary:
  #   "User"           — a signed-in staff member
  #   "BookingRequest" — an anonymous guest, identified by their request (Step 7)
  #   "System"         — this constant (actor_id 0)
  SYSTEM = :system

  def self.record(actor:, action:, subject: nil, metadata: {})
    actor_type, actor_id = actor == SYSTEM ? [ "System", 0 ] : [ actor.class.name, actor.id ]
    AuditEntry.create!(
      actor_type:, actor_id:,
      action:, subject_type: subject&.class&.name, subject_id: subject&.id,
      metadata:, occurred_at: Time.current
    )
  end
end
