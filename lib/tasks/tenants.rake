namespace :tenants do
  # Usage (names cannot contain commas — rake argument syntax):
  #   bin/rails 'tenants:bootstrap[clinic-c,Clinic C,owner@example.com]'
  # Production:
  #   bin/kamal app exec "bin/rails 'tenants:bootstrap[clinic-c,Clinic C,owner@example.com]'"
  desc "Create a tenant and its first admin; prints the one-time invitation link"
  task :bootstrap, %i[subdomain name admin_email] => :environment do |_task, args|
    result = TenantBootstrap.call(subdomain: args[:subdomain], name: args[:name],
                                  admin_email: args[:admin_email])
    puts "Created tenant #{result.tenant.subdomain} (id #{result.tenant.id})."
    puts "One-time invitation link for #{result.admin.email_address} (expires in 7 days):"
    puts result.invitation_url
  rescue TenantBootstrap::Error, ActiveRecord::RecordInvalid => e
    abort "Bootstrap refused: #{e.message}"
  end
end
