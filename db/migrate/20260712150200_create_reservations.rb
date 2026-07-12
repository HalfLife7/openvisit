class CreateReservations < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :reservations do |t|
      t.references :resource, null: false, foreign_key: true
      # appointment_id arrives in Step 5 — appointments don't exist yet, and
      # that's the point: the constraint is proven bare first.
      t.timestamptz :starts_at, null: false
      t.timestamptz :ends_at,   null: false
      t.string :status, null: false, default: "booked" # booked | held | cancelled
      t.timestamptz :expires_at                        # for held (Phase 4 waitlist), dormant
      t.timestamps
    end
    add_tenant_scoping :reservations
    add_check_constraint :reservations, "ends_at > starts_at", name: "reservation_range_valid"
    add_check_constraint :reservations, "status IN ('booked','held','cancelled')", name: "reservation_status_valid"
  end
end
