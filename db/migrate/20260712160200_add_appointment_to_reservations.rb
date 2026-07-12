class AddAppointmentToReservations < ActiveRecord::Migration[8.1]
  def change
    # Only Step 4's bare test rows ever existed; production has none (verify
    # on the droplet before deploy: SELECT COUNT(*) FROM reservations).
    # TRUNCATE, not DELETE: FORCE RLS binds even the owner role, so with no
    # app.current_tenant set a DELETE matches zero rows and any survivors
    # would fail the NOT NULL add_reference below. TRUNCATE is not policy-
    # filtered — it clears the table regardless of tenant context.
    reversible do |dir|
      dir.up { execute "TRUNCATE reservations" }
    end
    add_reference :reservations, :appointment, null: false, foreign_key: true
  end
end
