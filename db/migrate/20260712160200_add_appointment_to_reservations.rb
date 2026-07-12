class AddAppointmentToReservations < ActiveRecord::Migration[8.1]
  def change
    # Only Step 4's bare test rows ever existed; production has none (verify
    # on the droplet before deploy: SELECT COUNT(*) FROM reservations).
    execute "DELETE FROM reservations"
    add_reference :reservations, :appointment, null: false, foreign_key: true
  end
end
