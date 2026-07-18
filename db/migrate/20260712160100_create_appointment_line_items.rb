class CreateAppointmentLineItems < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :appointment_line_items do |t|
      t.references :appointment, null: false, foreign_key: true
      # Lineage only — points at the service ROW, never re-read for pricing.
      t.references :service, null: false, foreign_key: true
      t.integer :duration_minutes, null: false # snapshot at booking time
      t.integer :price_cents,      null: false # snapshot at booking time
      t.integer :position, null: false, default: 0
      t.timestamps
    end
    add_tenant_scoping :appointment_line_items
  end
end
