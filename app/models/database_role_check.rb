# The deploy gate behind /up (Phase 2 Step 1). kamal-proxy only switches
# traffic to a new container whose /up returns 200, so a deploy connected as
# the wrong login never goes live and the old container keeps serving.
# Returns a list of problems; empty means safe.
module DatabaseRoleCheck
  def self.problems(connection = ActiveRecord::Base.connection)
    row = connection.select_one(<<~SQL)
      SELECT r.rolsuper, r.rolbypassrls,
             EXISTS (SELECT 1 FROM pg_tables
                      WHERE schemaname = 'public' AND tableowner = current_user) AS owns_tables,
             has_table_privilege('public.audit_entries', 'UPDATE')
               OR has_table_privilege('public.audit_entries', 'DELETE') AS audit_mutable
        FROM pg_roles r
       WHERE r.rolname = current_user
    SQL

    [].tap do |problems|
      problems << "superuser"     if row["rolsuper"]
      problems << "bypasses RLS"  if row["rolbypassrls"]
      problems << "owns tables (FORCE RLS is the only thing binding an owner)" if row["owns_tables"]
      problems << "can modify audit_entries" if row["audit_mutable"]
    end
  end
end
