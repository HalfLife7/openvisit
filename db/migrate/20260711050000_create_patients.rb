class CreatePatients < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def change
    create_table :patients do |t|
      # All PHI columns are string/text — ActiveRecord Encryption requires it.
      t.string :first_name, null: false
      t.string :last_name,  null: false
      t.string :date_of_birth            # ISO-8601 string, encrypted
      t.string :email                    # deterministic — the ONE lookup field
      t.string :phone
      t.text   :address
      t.string :health_card_number
      t.timestamptz :deleted_at          # soft delete from day one
      t.timestamps
    end
    add_tenant_scoping :patients
  end
end
