# One immutable audit fact (guide 8.1). Rows are written through
# Audit.record and never change: readonly? blocks ORM updates and destroys,
# and the database REVOKEs UPDATE/DELETE from the runtime role — that second
# layer holds even against compromised app code. Fully tenant-scoped and
# RLS'd like any other tenant-owned table.
class AuditEntry < ApplicationRecord
  acts_as_tenant(:tenant)

  validates :actor_type, :actor_id, :action, :occurred_at, presence: true

  def readonly?
    persisted?
  end
end
