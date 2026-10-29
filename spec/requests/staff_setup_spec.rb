require "rails_helper"

# First run (Phase 2 Step 1): a clinic made by tenants:bootstrap has no
# location, practitioner or service yet. The calendar and booking form used
# to 404 on Location.first!; now they send staff to a setup checklist, which
# admins act on and everyone else is told to ask an admin about.
RSpec.describe "Staff clinic setup", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  def add_location(tenant) = as_tenant(tenant) { create(:location, tenant:) }
  def add_service(tenant) = as_tenant(tenant) { create(:service, tenant:) }

  def add_bookable_practitioner(tenant)
    as_tenant(tenant) do
      practitioner = create(:user, tenant:, role: "practitioner")
      create(:resource, tenant:, user: practitioner)
      practitioner
    end
  end

  def set_up_fully(tenant)
    add_location(tenant)
    add_bookable_practitioner(tenant)
    add_service(tenant)
  end

  def page = Nokogiri::HTML(response.body)
  def checklist = page.css("#setup_checklist li").map { |item| item.text.squish }
  def checklist_links = page.css("#setup_checklist a").map { |link| link["href"] }

  def checklist_items = [ "Location", "At least one bookable practitioner", "At least one service" ]

  # Exact list, so an empty or missing checklist can never pass.
  def expect_checklist(*states)
    expect(checklist).to eq(checklist_items.zip(states).map { |item, state| "#{item}: #{state}" })
  end

  describe "an empty clinic" do
    before { sign_in_as "admin" }

    it "sends the calendar to setup instead of a 404" do
      get "/calendar"
      expect(response).to redirect_to("http://app.openvisit.ca/setup")
      follow_redirect!
      expect(response).to have_http_status(:ok)
      expect(page.text).to include("Finish setting up your clinic first.")
    end

    it "sends the booking form to setup instead of a 404" do
      get "/appointments/new"
      expect(response).to redirect_to("http://app.openvisit.ca/setup")
    end

    it "lists every missing item for an admin, each linked to the screen that fixes it" do
      get "/setup"
      expect(response).to have_http_status(:ok)
      expect_checklist("to do", "to do", "to do")
      expect(checklist_links).to eq(%w[/locations/new /users /services/new])
      expect(page.text).not_to include("Ask your clinic's admin")
    end

    it "points the dashboard at setup" do
      get "/"
      expect(page.at_css("a[href='/setup']")&.text).to eq("Finish setting up your clinic")
    end
  end

  it "tells non-admins to ask an admin, with no links to admin screens" do
    sign_in_as "reception"

    get "/setup"

    expect(response).to have_http_status(:ok)
    expect_checklist("to do", "to do", "to do")
    expect(checklist_links).to be_empty
    expect(page.text).to include("Ask your clinic's admin to finish setting up.")
  end

  describe "a partly set-up clinic" do
    before do
      sign_in_as "admin"
      add_location(clinic_a)
    end

    it "marks what is done" do
      get "/setup"
      expect_checklist("done", "to do", "to do")
    end

    it "still sends the calendar to setup while nobody is bookable" do
      get "/calendar"
      expect(response).to redirect_to("http://app.openvisit.ca/setup")
    end

    it "opens the calendar once a bookable practitioner exists" do
      add_bookable_practitioner(clinic_a)
      get "/calendar"
      expect(response).to have_http_status(:ok)
    end
  end

  describe "a fully set-up clinic" do
    before do
      sign_in_as "admin"
      set_up_fully(clinic_a)
    end

    it "shows every item done" do
      get "/setup"
      expect_checklist("done", "done", "done")
    end

    it "drops the setup link from the dashboard" do
      get "/"
      expect(response).to have_http_status(:ok)
      expect(page.at_css("a[href='/setup']")).to be_nil
    end
  end

  # The checklist reads tenant data: another clinic's location, practitioner
  # and service must never count toward this one.
  it "counts only the signed-in clinic's own setup" do
    set_up_fully(clinic_b)
    sign_in_as "admin"

    get "/setup"
    expect_checklist("to do", "to do", "to do")

    get "/calendar"
    expect(response).to redirect_to("http://app.openvisit.ca/setup")
  end

  it "requires sign-in" do
    get "/setup"
    expect(response).to redirect_to("http://app.openvisit.ca/session/new")
  end
end
