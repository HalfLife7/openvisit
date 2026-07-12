class DropNotes < ActiveRecord::Migration[8.1]
  # The Note scratch model carried tenant scoping (Step 4), RLS (Step 5),
  # the isolation suite (Step 6), and the deterministic-encryption proof
  # (Step 8). Patients now carries all of it for real — the scaffold comes
  # down. The table held only throwaway dev data; no way back.
  def up
    drop_table :notes
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end
end
