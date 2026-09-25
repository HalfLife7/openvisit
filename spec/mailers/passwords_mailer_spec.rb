require "rails_helper"

RSpec.describe PasswordsMailer do
  let(:tenant) { Tenant.create!(name: "Mailer Probe", subdomain: "mailer-probe") }
  let(:user) { ActsAsTenant.with_tenant(tenant) { create(:user, tenant:) } }
  let(:mail) { described_class.reset(user) }

  def reset_links
    [ mail.html_part.body.to_s, mail.text_part.body.to_s ]
      .flat_map { |body| URI.extract(body, %w[http https]) }
      .map { |link| link.delete_suffix(".") }
      .uniq
  end

  it "sends from the no-reply address" do
    expect(mail.from).to eq([ "no-reply@openvisit.ca" ])
  end

  # The password routes live only under the app. subdomain constraint; a
  # link on any other host (it was example.com) is a dead link that also
  # hands the live reset token to a third party.
  it "links to the password reset page on the staff host" do
    expect(reset_links).not_to be_empty
    reset_links.each do |link|
      expect(URI(link).host.split(".").first).to eq("app")
      expect(Rails.application.routes.recognize_path(link))
        .to include(controller: "staff/passwords", action: "edit")
    end
  end
end
