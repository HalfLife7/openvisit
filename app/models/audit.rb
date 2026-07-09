# The one write path for the audit log (guide 8.1). Convention: every
# controller action that reads or writes patient data calls Audit.record —
# added as each feature is built, never retrofitted. Callers must be under
# full tenant context (both layers), like any other tenant-owned write.
# metadata carries ids and event facts only — never PHI.
module Audit
  def self.record(actor:, action:, subject: nil, metadata: {})
    AuditEntry.create!(
      actor_type: actor.class.name, actor_id: actor.id,
      action:, subject_type: subject&.class&.name, subject_id: subject&.id,
      metadata:, occurred_at: Time.current
    )
  end
end
