class CreateRecoveryCodes < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def up
    create_table :recovery_codes do |t|
      t.references :user, null: false, foreign_key: true
      # Only the bcrypt digest is ever stored; the plaintext code is shown
      # once at generation and never persisted (guide 7.3).
      t.string :code_digest, null: false
      t.datetime :used_at

      t.timestamps
    end
    add_tenant_scoping :recovery_codes
  end

  def down
    drop_table :recovery_codes
  end
end
