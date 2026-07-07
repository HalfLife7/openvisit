class CreateTotpCredentials < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def up
    create_table :totp_credentials do |t|
      t.references :user, null: false, foreign_key: true, index: { unique: true }
      # Plaintext until Step 8 wires the KeySource seam — the guide's
      # sanctioned circle-back. This table is why users could stay un-RLS'd:
      # the secret lives here, behind the full fail-closed tenant policy,
      # and is only ever read after the tenant is known.
      t.string :secret, null: false

      t.timestamps
    end
    add_tenant_scoping :totp_credentials
  end

  def down
    drop_table :totp_credentials
  end
end
