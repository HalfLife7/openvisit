class CreatePractitionerServices < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :practitioner_services do |t|
      t.references :user,    null: false, foreign_key: true
      t.references :service, null: false, foreign_key: true
      # Nullable = inherit the service default.
      t.integer :duration_minutes
      t.integer :price_cents
      t.timestamps
    end
    add_tenant_scoping :practitioner_services
    # Global, not per-tenant — both FKs are already tenant-bound by RLS
    # (guide 3.2 gotcha), and simpler than a three-column index.
    add_index :practitioner_services, [ :user_id, :service_id ], unique: true
  end
end
