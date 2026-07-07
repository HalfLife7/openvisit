ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"
require_relative "support/tenant_rls_helpers"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Tenant-owned test data is built with factories, never fixtures — the
    # factory path exercises validations, acts_as_tenant, and RLS as the
    # runtime role. Factories must never default a tenant silently.
    include FactoryBot::Syntax::Methods

    include TenantRlsHelpers
  end
end
