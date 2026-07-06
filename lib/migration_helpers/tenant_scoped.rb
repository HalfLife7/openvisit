module MigrationHelpers
  module TenantScoped
    # Adds tenant_id, index, RLS enable+force, and the tenant policy in one call.
    # Every tenant-owned table goes through here — never hand-written.
    #
    # Fail-closed: current_setting(..., true) returns NULL when unset, NULLIF
    # handles empty string, and a NULL comparison matches NO rows — unset
    # tenant means zero rows, never all rows. WITH CHECK blocks writes
    # carrying a foreign tenant_id. FORCE makes even the table owner obey.
    def add_tenant_scoping(table)
      add_reference table, :tenant, null: false, foreign_key: true unless column_exists?(table, :tenant_id)
      execute <<~SQL
        ALTER TABLE #{table} ENABLE ROW LEVEL SECURITY;
        ALTER TABLE #{table} FORCE ROW LEVEL SECURITY;
        CREATE POLICY tenant_isolation ON #{table}
          USING (tenant_id = NULLIF(current_setting('app.current_tenant', true), '')::bigint)
          WITH CHECK (tenant_id = NULLIF(current_setting('app.current_tenant', true), '')::bigint);
      SQL
    end
  end
end
