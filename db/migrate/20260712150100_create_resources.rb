class CreateResources < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :resources do |t|
      t.string :kind, null: false                # "practitioner" (rooms/equipment later, no schema change)
      # index: false — the partial unique index below is the only user_id
      # index this table needs.
      t.references :user, foreign_key: true, index: false # set when kind = practitioner
      t.references :location, foreign_key: true  # for rooms/equipment later; nullable now
      t.timestamptz :deactivated_at
      t.timestamps
    end
    add_tenant_scoping :resources
    # One resource per practitioner; partial so later userless kinds coexist.
    add_index :resources, :user_id, unique: true, where: "user_id IS NOT NULL"
  end
end
