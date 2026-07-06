class AddTenantScopingToNotes < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def up
    add_tenant_scoping :notes
  end

  def down
    execute <<~SQL
      DROP POLICY tenant_isolation ON notes;
      ALTER TABLE notes NO FORCE ROW LEVEL SECURITY;
      ALTER TABLE notes DISABLE ROW LEVEL SECURITY;
    SQL
  end
end
