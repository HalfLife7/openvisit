class AddNoOverlapConstraintToReservations < ActiveRecord::Migration[8.1]
  # The double-booking guarantee (plan §6). Deliberately its own migration:
  # this diff IS the guarantee's meaning. tstzrange default bounds are [) —
  # half-open — so back-to-back reservations don't conflict; only cancelled
  # rows are exempt (held blocks — Phase 4 waitlist depends on it). No
  # tenant_id in the constraint on purpose: resource_id WITH = already means
  # only same-resource rows can collide, and resources are tenant-owned.
  def up
    execute <<~SQL
      ALTER TABLE reservations
        ADD CONSTRAINT no_overlapping_reservations
        EXCLUDE USING gist (
          resource_id WITH =,
          tstzrange(starts_at, ends_at) WITH &&
        )
        WHERE (status <> 'cancelled');
    SQL
  end

  def down
    execute "ALTER TABLE reservations DROP CONSTRAINT no_overlapping_reservations;"
  end
end
