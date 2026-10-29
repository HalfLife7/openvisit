namespace :db do
  # Run by bin/docker-entrypoint as the owner, after db:prepare. Idempotent.
  # bin/provision_db_roles revokes these too, but only for tables that existed
  # when it ran; a fresh environment's audit_entries is created afterwards by
  # db:prepare, and the owner's default privileges would grant UPDATE/DELETE.
  desc "Re-assert audit_entries is append-only for the runtime login"
  task enforce_append_only: :environment do
    runtime = ENV.fetch("OPENVISIT_RUNTIME_DB_USER")
    connection = ActiveRecord::Base.connection
    connection.execute(
      "REVOKE UPDATE, DELETE, TRUNCATE ON public.audit_entries FROM #{connection.quote_table_name(runtime)}"
    )
  end
end
