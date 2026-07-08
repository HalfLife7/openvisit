class CreateAuditEntries < ActiveRecord::Migration[8.1]
  include MigrationHelpers::TenantScoped

  def up
    create_table :audit_entries do |t|
      t.string :actor_type, null: false
      t.bigint :actor_id, null: false
      t.string :action, null: false
      t.string :subject_type
      t.bigint :subject_id
      t.jsonb :metadata, null: false, default: {}
      t.datetime :occurred_at, null: false

      t.timestamps
    end
    add_tenant_scoping :audit_entries

    # Append-only at the database level (guide 8.1): the runtime role can
    # never rewrite history, even from compromised app code. The model's
    # readonly? is convenience; this REVOKE is the guarantee. Guarded
    # because a fresh database may not have the role yet — and grants don't
    # survive structure.sql anyway (pg_dump -x), so bin/setup_db_roles
    # re-applies this same revoke after its blanket grant.
    execute <<~SQL
      DO $$
      BEGIN
        IF EXISTS (SELECT FROM pg_roles WHERE rolname = 'openvisit_runtime') THEN
          REVOKE UPDATE, DELETE ON audit_entries FROM openvisit_runtime;
        END IF;
      END
      $$;
    SQL
  end

  def down
    drop_table :audit_entries
  end
end
