class CreateAppointments < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :appointments do |t|
      t.references :patient,  null: false, foreign_key: true
      t.references :location, null: false, foreign_key: true
      t.timestamptz :starts_at, null: false # service time only — buffer lives on the reservation
      t.timestamptz :ends_at,   null: false
      t.string :status, null: false, default: "booked"
      t.string :source, null: false, default: "staff" # "online" dormant until Phase 2
      t.timestamps
    end
    add_tenant_scoping :appointments
    add_check_constraint :appointments,
      "status IN ('booked','arrived','completed','cancelled','no_show')", name: "appointment_status_valid"
    add_index :appointments, :starts_at
  end
end
