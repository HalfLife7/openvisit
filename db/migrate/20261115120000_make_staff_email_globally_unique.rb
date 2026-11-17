class MakeStaffEmailGloballyUnique < ActiveRecord::Migration[8.1]
  # Staff sign-in looks a user up by email ACROSS tenants (users is the RLS
  # exemption), so the address must be unique across tenants too, not only
  # within one (Phase 2 Step 1 review; reverses Phase 0's per-tenant rule).
  # Fails on a database that already holds a cross-tenant duplicate. Check
  # the droplet before deploying:
  #   SELECT email_address, COUNT(*) FROM users GROUP BY 1 HAVING COUNT(*) > 1;
  def change
    remove_index :users, %i[tenant_id email_address], unique: true,
                 name: "index_users_on_tenant_id_and_email_address"
    add_index :users, :email_address, unique: true
  end
end
