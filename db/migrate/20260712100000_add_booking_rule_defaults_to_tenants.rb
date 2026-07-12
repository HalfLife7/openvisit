class AddBookingRuleDefaultsToTenants < ActiveRecord::Migration[8.1]
  def change
    # Dormant until Phase 2 (guide 3.2) — the base layer of the
    # most-specific-wins resolver. Non-null so effective_* never returns nil.
    add_column :tenants, :min_lead_time_minutes,     :integer, null: false, default: 120
    add_column :tenants, :booking_horizon_days,      :integer, null: false, default: 90
    add_column :tenants, :cancellation_window_hours, :integer, null: false, default: 24
    add_column :tenants, :slot_granularity_minutes,  :integer, null: false, default: 15
  end
end
