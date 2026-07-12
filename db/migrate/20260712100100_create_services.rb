class CreateServices < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :services do |t|
      t.string  :name, null: false
      t.integer :duration_minutes, null: false
      t.integer :buffer_minutes,   null: false, default: 0
      t.integer :price_cents,      null: false
      t.boolean :online_bookable,  null: false, default: false # dormant until Phase 2
      # Booking-rule overrides — nullable = inherit the tenant default.
      t.integer :min_lead_time_minutes
      t.integer :booking_horizon_days
      t.integer :cancellation_window_hours
      t.integer :slot_granularity_minutes
      t.timestamptz :deleted_at # retire services without breaking booked history
      t.timestamps
    end
    add_tenant_scoping :services
  end
end
