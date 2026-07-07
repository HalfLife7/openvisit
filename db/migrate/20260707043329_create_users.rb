class CreateUsers < ActiveRecord::Migration[8.1]
  def change
    # Users are tenant-owned but deliberately NOT run through
    # add_tenant_scoping — the sanctioned exemption (decided 2026-07-07, see
    # the Step 7 note in docs/phase-0-implementation-guide.md). Staff log in
    # on the flat app. surface, where the tenant is only known AFTER the user
    # row is read; a fail-closed RLS policy on users would make login
    # impossible. The sensitive second-factor material does NOT live here:
    # TOTP secrets and recovery codes are in their own fully RLS'd tables,
    # read only after the tenant is known. What this table concedes to a
    # compromised app layer is emails + slow-to-crack bcrypt digests.
    create_table :users do |t|
      t.references :tenant, null: false, foreign_key: true
      t.string :email_address, null: false
      t.string :password_digest, null: false
      t.string :role, null: false
      # Stays false until TOTP enrollment is confirmed with a valid code.
      t.boolean :otp_required, null: false, default: false

      t.timestamps
    end
    # Per-clinic accounts: the same person can hold a separate account at
    # each clinic (plan §5), so email uniqueness is scoped to the tenant.
    add_index :users, [ :tenant_id, :email_address ], unique: true
  end
end
