# Base for the anonymous public surface (clinic subdomains + apex). The
# tenant comes from the subdomain; the authenticated staff session is never
# consulted here — booking and staff are separate origins by design (plan §4).
class PublicController < ApplicationController
  include TenantResolvable

  around_action :with_tenant_transaction
end
