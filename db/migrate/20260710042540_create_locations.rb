class CreateLocations < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :locations do |t|
      t.string :name, null: false
      t.string :time_zone, null: false   # IANA identifier, e.g. "America/Toronto"
      t.timestamps
    end
    add_tenant_scoping :locations
  end
end
