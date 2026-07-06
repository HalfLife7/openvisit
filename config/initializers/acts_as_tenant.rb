ActsAsTenant.configure do |config|
  config.require_tenant = true   # queries with no tenant set RAISE — never silently unscoped
end
