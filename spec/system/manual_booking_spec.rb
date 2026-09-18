require "rails_helper"

# Step 7 gate, system level: the full manual booking loop through a real
# browser — slot click → patient search → book → calendar; a conflicting
# attempt reads a usable error; cancel frees the slot.
RSpec.describe "Manual booking", type: :system do
  let(:clinic_a) { tenants(:clinic_a) }

  let!(:staff) do
    as_tenant(clinic_a) do
      create(:user, :with_totp, tenant: clinic_a,
             email_address: "desk@clinic-a.test", password: "pw-123456789")
    end
  end
  let(:secret) { as_tenant(clinic_a) { staff.totp_credential.secret } }

  let!(:world) do
    as_tenant(clinic_a) do
      practitioner = create(:user, tenant: clinic_a, role: "practitioner",
                            email_address: "dr.sys@clinic-a.test")
      create(:resource, tenant: clinic_a, user: practitioner)
      {
        location: create(:location, tenant: clinic_a, time_zone: "America/Toronto"),
        practitioner:,
        service: create(:service, tenant: clinic_a, name: "Systemic consult",
                        duration_minutes: 60, buffer_minutes: 15)
      }
    end
  end

  let!(:patient) do
    create_patient!(clinic_a, tenant: clinic_a, first_name: "Sasha", last_name: "Sysbook")
  end

  def sign_in
    visit staff_url
    fill_in "email_address", with: "desk@clinic-a.test"
    fill_in "password", with: "pw-123456789"
    click_button "Sign in"
    fill_in "otp_code", with: ROTP::TOTP.new(secret).now
    click_button "Verify"
    expect(page).to have_content("#{clinic_a.name} — staff")
  end

  def visit_calendar(date: "2026-07-15")
    visit staff_url("/calendar?date=#{date}&practitioner_id=#{world[:practitioner].id}")
  end

  def book_via_model!(starts_at:)
    as_tenant(clinic_a) do
      Appointment.book!(patient:, practitioner: world[:practitioner],
                        service: world[:service], location: world[:location], starts_at:)
    end
  end

  it "books from an empty calendar slot through patient search and sees it on the calendar" do
    sign_in
    visit_calendar

    find("a[aria-label='Book 2026-07-15 10:00']").click
    expect(page).to have_content("New appointment")
    expect(page).to have_field("appointment_starts_at", with: "2026-07-15T10:00")

    fill_in "q", with: "Sysbook"
    click_button "Search patients"
    click_link "Sasha Sysbook"
    expect(page).to have_css(".picked-patient", text: "Sasha Sysbook")

    select "Systemic consult", from: "appointment_service_id"
    click_button "Book appointment"

    expect(page).to have_content("Appointment booked.")
    expect(page).to have_css(".appointment .patient", text: "Sasha Sysbook")
    expect(page).to have_css(".appointment .time", text: "10:00")
  end

  it "renders a usable conflict error on an overlapping booking attempt" do
    book_via_model!(starts_at: Time.utc(2026, 7, 15, 18)) # 14:00 EDT
    sign_in
    visit_calendar

    find("a[aria-label='Book 2026-07-15 14:30']").click
    fill_in "q", with: "Sysbook"
    click_button "Search patients"
    click_link "Sasha Sysbook"
    expect(page).to have_css(".picked-patient", text: "Sasha Sysbook")
    click_button "Book appointment"

    expect(page).to have_content("That time conflicts with an existing booking")
    # The form survives the round trip — the submitted time is still there.
    expect(page).to have_field("appointment_starts_at", with: "2026-07-15T14:30")
  end

  it "cancels from the appointment page and the slot frees up on the calendar" do
    book_via_model!(starts_at: Time.utc(2026, 7, 15, 18))
    sign_in
    visit_calendar
    expect(page).to have_css(".appointment .patient", text: "Sasha Sysbook")

    find(".appointment a").click
    expect(page).to have_content("Sasha Sysbook")
    expect(page).to have_content("$50.00") # snapshot from the factory default

    click_button "Cancel"

    expect(page).to have_content("Appointment cancelled — the slot is free.")
    expect(page).to have_no_css(".appointment"),
      "a cancelled appointment must disappear from the calendar"
  end
end
