require "rails_helper"

# Staff calendar, read-only (Phase 1 Step 6). Every rendered time is the
# LOCATION's wall clock — never the server's, never UTC — and a "day" is the
# location's civil day: 23, 24, or 25 hours depending on DST. The calendar
# shows patient names, so every render leaves a calendar.viewed audit trace
# with ids and dates only.
RSpec.describe "Staff calendar", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  # A minimal bookable world: one location (carrying the zone under test),
  # one bookable practitioner, one buffer-less 30-minute service so window
  # boundary math in these specs stays exact.
  def build_world(tenant, time_zone:)
    as_tenant(tenant) do
      practitioner = create(:user, tenant:, role: "practitioner")
      create(:resource, tenant:, user: practitioner)
      {
        location: create(:location, tenant:, time_zone:),
        practitioner:,
        service: create(:service, tenant:, duration_minutes: 30, buffer_minutes: 0)
      }
    end
  end

  # Book through the one sanctioned entrance — the calendar renders what
  # book! wrote, so the spec fixture path and production path are the same.
  def book!(world, tenant:, starts_at:, first_name:, last_name:)
    as_tenant(tenant) do
      patient = create(:patient, tenant:, first_name:, last_name:)
      Appointment.book!(patient:, practitioner: world[:practitioner],
                        service: world[:service], location: world[:location], starts_at:)
    end
  end

  def get_calendar(world, date: nil, view: nil)
    get "/calendar", params: { practitioner_id: world[:practitioner].id, date:, view: }.compact
  end

  # Slot labels repeat every rendered time of day, so a bare
  # body.include?("14:00") is vacuous — assertions anchor to the appointment
  # blocks themselves.
  def appointment_blocks
    Nokogiri::HTML(response.body).css(".appointment")
  end

  def block_for(patient_name)
    appointment_blocks.find { |block| block.text.include?(patient_name) }
  end

  def expect_appointment(patient_name, at:)
    block = block_for(patient_name)
    expect(block).to be_present, "expected an appointment block for #{patient_name}"
    expect(block.css(".time").text).to eq(at)
  end

  def audit_entries(action, tenant: clinic_a)
    as_tenant(tenant) { AuditEntry.where(action:).order(:id).to_a }
  end

  describe "authorization" do
    it "redirects unauthenticated access to sign-in" do
      get "/calendar"
      expect(response.headers["Location"]).to end_with("/session/new")
    end
  end

  describe "timezone rendering" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "renders a summer UTC instant at Toronto EDT wall time" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Edna", last_name: "Summers")

      get_calendar(world, date: "2026-07-15")
      expect(response).to have_http_status(:ok)
      expect_appointment("Edna Summers", at: "14:00")
    end

    it "renders the same UTC hour an hour earlier on the wall in winter (EST)" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 1, 15, 18),
            first_name: "Wenda", last_name: "Winters")

      get_calendar(world, date: "2026-01-15")
      expect_appointment("Wenda Winters", at: "13:00")
    end

    it "defaults to today in the LOCATION's zone, not the server's UTC date" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Toni", last_name: "Tonight")

      # 02:00Z on Jul 16 is still 22:00 Jul 15 in Toronto — a UTC "today"
      # would open tomorrow's (empty) page.
      travel_to Time.utc(2026, 7, 16, 2) do
        get_calendar(world)
      end
      expect_appointment("Toni Tonight", at: "14:00")
    end
  end

  describe "a Vancouver location (the zone comes from the location, not the server or a constant)" do
    let(:world) { build_world(clinic_b, time_zone: "America/Vancouver") }

    before do
      world
      sign_in_as "reception", tenant: clinic_b
    end

    it "renders the same UTC instant three hours earlier than Toronto" do
      book!(world, tenant: clinic_b, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Vance", last_name: "Couver")

      get_calendar(world, date: "2026-07-15")
      expect_appointment("Vance Couver", at: "11:00")
    end
  end

  describe "DST transition days (America/Toronto)" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "renders both sides of spring-forward on the 23-hour day at correct local labels" do
      # 06:00Z is 01:00 EST (before the 2 a.m. jump); 18:00Z is 14:00 EDT.
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 3, 8, 6),
            first_name: "Early", last_name: "Standard")
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 3, 8, 18),
            first_name: "Later", last_name: "Daylight")

      get_calendar(world, date: "2026-03-08")
      expect_appointment("Early Standard", at: "01:00")
      expect_appointment("Later Daylight", at: "14:00")
    end

    it "renders both sides of fall-back on the 25-hour day at correct local labels" do
      # 04:30Z is 00:30 EDT (before the fall-back); 18:00Z is 13:00 EST.
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 11, 1, 4, 30),
            first_name: "Still", last_name: "Daylight")
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 11, 1, 18),
            first_name: "Now", last_name: "Standard")

      get_calendar(world, date: "2026-11-01")
      expect_appointment("Still Daylight", at: "00:30")
      expect_appointment("Now Standard", at: "13:00")
    end

    it "keeps the post-fall-back UTC morning inside the PREVIOUS local day" do
      # Midnight EST after fall-back is 05:00Z, so 04:30–05:00Z on Nov 2 UTC
      # is 23:30–00:00 on Nov 1 local — the 25-hour day owns it entirely.
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 11, 2, 4, 30),
            first_name: "Late", last_name: "Nighter")

      get_calendar(world, date: "2026-11-01")
      expect_appointment("Late Nighter", at: "23:30")

      get_calendar(world, date: "2026-11-02")
      expect(block_for("Late Nighter")).to be_nil,
        "an appointment ending at local midnight must not leak into the next civil day"
    end
  end

  describe "week view" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "spans exactly the local Monday-to-Sunday window" do
      # EDT midnight is 04:00Z. The week of Wed Jul 15 runs Mon Jul 13
      # 00:00 EDT (04:00Z) to Mon Jul 20 00:00 EDT (04:00Z, exclusive).
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 13, 4, 30),
            first_name: "Monday", last_name: "Opener")
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 20, 3, 30),
            first_name: "Sunday", last_name: "Closer")
      # 03:30–04:00Z Jul 13 is 23:30–24:00 Sunday Jul 12 — previous week.
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 13, 3, 30),
            first_name: "Sunday", last_name: "Before")
      # 04:00Z Jul 20 is 00:00 Monday Jul 20 — next week.
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 20, 4),
            first_name: "Monday", last_name: "After")

      get_calendar(world, date: "2026-07-15", view: "week")
      expect(response).to have_http_status(:ok)

      expect_appointment("Monday Opener", at: "00:30")
      expect_appointment("Sunday Closer", at: "23:30")
      expect(block_for("Sunday Before")).to be_nil,
        "the last Sunday of the previous local week is outside the window"
      expect(block_for("Monday After")).to be_nil,
        "the first Monday of the next local week is outside the window"
    end

    it "renders seven day columns, Monday first" do
      get_calendar(world, date: "2026-07-15", view: "week")

      ids = Nokogiri::HTML(response.body).css("[id^='day-']").map { |n| n["id"] }
      expect(ids).to eq(%w[
        day-2026-07-13 day-2026-07-14 day-2026-07-15 day-2026-07-16
        day-2026-07-17 day-2026-07-18 day-2026-07-19
      ])
    end
  end

  describe "appointment statuses" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "hides cancelled appointments; completed and no_show render with their badge" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 14),
            first_name: "Betty", last_name: "Booked")
      done      = book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 15),
                        first_name: "Deena", last_name: "Done")
      ghost     = book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 16),
                        first_name: "Nora", last_name: "Noshow")
      cancelled = book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 17),
                        first_name: "Cara", last_name: "Cancelled")
      as_tenant(clinic_a) do
        done.transition_to!("completed")
        ghost.transition_to!("no_show")
        cancelled.cancel!
      end

      get_calendar(world, date: "2026-07-15")

      expect(block_for("Betty Booked").css(".badge").text).to eq("booked")
      expect(block_for("Deena Done").css(".badge").text).to eq("completed")
      expect(block_for("Nora Noshow").css(".badge").text).to eq("no_show")
      expect(response.body).not_to include("Cara Cancelled"),
        "a cancelled appointment must not render — its slot is free"
    end

    it "shows the service name from the line item on the block" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 14),
            first_name: "Sara", last_name: "Serviced")

      get_calendar(world, date: "2026-07-15")
      service_name = as_tenant(clinic_a) { world[:service].name }
      expect(block_for("Sara Serviced").text).to include(service_name)
    end
  end

  describe "booking links (Step 7)" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "links every slot to the booking form prefilled with that slot's local time and practitioner" do
      get_calendar(world, date: "2026-07-15")

      links = Nokogiri::HTML(response.body).css(".slot a")
      expect(links.length).to eq(CalendarHelper::CALENDAR_ROWS)

      first = URI.parse(links.first["href"])
      expect(first.path).to eq("/appointments/new")
      expect(Rack::Utils.parse_query(first.query)).to eq(
        "practitioner_id" => world[:practitioner].id.to_s,
        "starts_at" => "2026-07-15T07:00"
      )
      last = Rack::Utils.parse_query(URI.parse(links.last["href"]).query)
      expect(last["starts_at"]).to eq("2026-07-15T20:45")
    end

    it "links each appointment block to its appointment page" do
      appointment = book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
                          first_name: "Linka", last_name: "Block")

      get_calendar(world, date: "2026-07-15")

      link = block_for("Linka Block").css("a").first
      expect(link).to be_present, "the appointment block must link to its show page"
      expect(link["href"]).to eq("/appointments/#{appointment.id}")
    end

    it "escapes the calendar turbo frame — booking links navigate the full page" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Framed", last_name: "Escape")
      get_calendar(world, date: "2026-07-15")

      doc = Nokogiri::HTML(response.body)
      (doc.css(".slot a") + block_for("Framed Escape").css("a")).each do |link|
        expect(link["data-turbo-frame"]).to eq("_top"),
          "#{link['href']} would navigate inside the calendar frame"
      end
    end
  end

  describe "audit trail" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "records calendar.viewed per render with ids and dates only — never PHI" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Auditha", last_name: "Hidden")

      get_calendar(world, date: "2026-07-15")
      get_calendar(world, date: "2026-07-15", view: "week")

      entries = audit_entries("calendar.viewed")
      expect(entries.length).to eq(2)
      expect(entries.first.metadata).to eq(
        "date" => "2026-07-15", "view" => "day", "practitioner_id" => world[:practitioner].id
      )
      expect(entries.last.metadata["view"]).to eq("week")
      entries.each do |entry|
        expect(entry.metadata.to_s).not_to include("Auditha"),
          "calendar audit metadata must never carry a patient name"
      end
    end
  end

  describe "tenant isolation" do
    let(:world_a) { build_world(clinic_a, time_zone: "America/Toronto") }
    let(:world_b) { build_world(clinic_b, time_zone: "America/Vancouver") }

    before do
      world_a
      world_b
      sign_in_as "reception"
    end

    it "never shows another tenant's patient names" do
      book!(world_b, tenant: clinic_b, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Foreign", last_name: "Patient")
      book!(world_a, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Local", last_name: "Patient")

      get_calendar(world_a, date: "2026-07-15")
      expect(response.body).to include("Local Patient")
      expect(response.body).not_to include("Foreign Patient"),
        "clinic A's calendar must never contain clinic B's patients"
    end

    it "404s a foreign practitioner_id" do
      get "/calendar", params: { practitioner_id: world_b[:practitioner].id, date: "2026-07-15" }
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "parameter handling" do
    let(:world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before do
      world
      sign_in_as "reception"
    end

    it "redirects garbage date params instead of 500ing" do
      get "/calendar", params: { date: "not-a-date" }
      expect(response).to redirect_to("http://app.openvisit.ca/calendar")
    end

    it "defaults to the first bookable practitioner" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18),
            first_name: "Default", last_name: "Shown")
      # A later-created second practitioner must not steal the default.
      build_world(clinic_a, time_zone: "America/Toronto")

      get "/calendar", params: { date: "2026-07-15" }
      expect(response).to have_http_status(:ok)
      expect_appointment("Default Shown", at: "14:00")
    end
  end

  # Guide 8.7: future appointments are kept when a practitioner is
  # deactivated, so their reservations keep blocking slots until staff
  # resolves each one — which requires the practitioner stays REACHABLE on
  # the calendar roster while encumbered (the booking form's select stays
  # strictly bookable; that's staff_appointments_spec's territory).
  describe "deactivated-but-encumbered practitioners (guide 8.7)" do
    let(:zone) { ActiveSupport::TimeZone["America/Toronto"] }
    let(:tomorrow_10am) { zone.parse("#{Date.current + 1} 10:00") }
    let!(:world) { build_world(clinic_a, time_zone: "America/Toronto") }
    let!(:colleague_world) { build_world(clinic_a, time_zone: "America/Toronto") }

    before { sign_in_as "reception" }

    def deactivate_with_cascade!(user)
      as_tenant(clinic_a) do
        user.update!(deactivated_at: Time.current)
        user.resource.update!(deactivated_at: Time.current)
      end
    end

    it "keeps an encumbered ex-practitioner on the roster with a working column" do
      appointment = book!(world, tenant: clinic_a, starts_at: tomorrow_10am,
                          first_name: "Still", last_name: "Blocking")
      deactivate_with_cascade!(world[:practitioner])

      # Reachable from a colleague's page…
      get "/calendar", params: { practitioner_id: colleague_world[:practitioner].id }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(world[:practitioner].email_address),
        "the roster must keep an encumbered ex-practitioner reachable"

      # …and their own column still renders the appointments needing attention.
      get_calendar(world, date: (Date.current + 1).iso8601)
      expect(response).to have_http_status(:ok)
      expect(block_for("Still Blocking")).to be_present

      expect(appointment.reload.status).to eq("booked")
    end

    it "drops them from the roster once their last future reservation is resolved" do
      appointment = book!(world, tenant: clinic_a, starts_at: tomorrow_10am,
                          first_name: "Last", last_name: "Encumbrance")
      deactivate_with_cascade!(world[:practitioner])

      as_tenant(clinic_a) { appointment.cancel! }

      get "/calendar", params: { practitioner_id: colleague_world[:practitioner].id }
      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(world[:practitioner].email_address),
        "an unencumbered ex-practitioner has no business on the roster"

      get_calendar(world)
      expect(response).to have_http_status(:not_found),
        "their column must stop being addressable once nothing needs attention"
    end

    it "never rosters a deactivated practitioner whose only reservations are past" do
      book!(world, tenant: clinic_a, starts_at: zone.parse("#{Date.current - 7} 10:00"),
            first_name: "Old", last_name: "History")
      deactivate_with_cascade!(world[:practitioner])

      get "/calendar", params: { practitioner_id: colleague_world[:practitioner].id }
      expect(response.body).not_to include(world[:practitioner].email_address)
    end

    # Review finding (PR #37): a rostered-but-not-bookable column must not
    # render slot booking links. The booking form's select is strictly
    # User.bookable, so a prefilled practitioner_id it can't honour would
    # leave the browser defaulting to someone else — a silent misbooking.
    describe "slot booking links" do
      def slot_links = Nokogiri::HTML(response.body).css("a.slot-book")
      def slots = Nokogiri::HTML(response.body).css(".day-grid .slot")

      it "renders an encumbered ex-practitioner's slots as plain labels" do
        book!(world, tenant: clinic_a, starts_at: tomorrow_10am,
              first_name: "Still", last_name: "Blocking")
        deactivate_with_cascade!(world[:practitioner])

        get_calendar(world, date: (Date.current + 1).iso8601)
        expect(response).to have_http_status(:ok)
        expect(slots.length).to eq(CalendarHelper::CALENDAR_ROWS), "the time grid itself still renders"
        expect(slot_links).to be_empty, "no slot may offer to book a practitioner the form can't book"
        expect(response.body).to include("Not bookable")
        # Their appointments stay one click away — that's the work list.
        expect(block_for("Still Blocking").at_css("a")).to be_present
      end

      it "treats an active user removed from booking the same way" do
        book!(world, tenant: clinic_a, starts_at: tomorrow_10am,
              first_name: "Removed", last_name: "Booking")
        as_tenant(clinic_a) { world[:practitioner].resource.update!(deactivated_at: Time.current) }

        get_calendar(world, date: (Date.current + 1).iso8601)
        expect(response).to have_http_status(:ok)
        expect(slot_links).to be_empty
      end

      it "keeps booking links on a bookable colleague's column" do
        get_calendar(colleague_world, date: (Date.current + 1).iso8601)
        expect(slot_links.length).to eq(CalendarHelper::CALENDAR_ROWS)
        expect(response.body).not_to include("Not bookable")
      end
    end
  end
end
