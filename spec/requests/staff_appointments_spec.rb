require "rails_helper"

# Manual booking flow (Phase 1 Step 7). Staff create, reschedule, cancel and
# progress appointments. Every wall-clock time submitted by the form is
# parsed in the LOCATION's zone — the server's zone must not exist in this
# codebase's vocabulary — and every mutation leaves a PHI-free audit trace.
RSpec.describe "Staff appointments", type: :request do
  let(:clinic_a) { tenants(:clinic_a) }
  let(:clinic_b) { tenants(:clinic_b) }

  before { host! "app.openvisit.ca" }

  # A bookable world: one location carrying the zone under test, a bookable
  # practitioner, a buffered service (60 + 15) and a patient. The buffer is
  # non-zero on purpose — reservations must span it.
  def build_world(tenant, time_zone: "America/Toronto")
    as_tenant(tenant) do
      practitioner = create(:user, tenant:, role: "practitioner")
      create(:resource, tenant:, user: practitioner)
      {
        location: create(:location, tenant:, time_zone:),
        practitioner:,
        service: create(:service, tenant:, duration_minutes: 60, buffer_minutes: 15, price_cents: 7_500),
        patient: create(:patient, tenant:, first_name: "Booker", last_name: "Prime")
      }
    end
  end

  let(:world) { build_world(clinic_a) }

  def book!(world, tenant:, starts_at:, patient: nil)
    as_tenant(tenant) do
      Appointment.book!(patient: patient || world[:patient], practitioner: world[:practitioner],
                        service: world[:service], location: world[:location], starts_at:)
    end
  end

  def post_create(world, starts_at:, patient_id: nil, practitioner_id: nil, service_id: nil)
    post "/appointments", params: { appointment: {
      patient_id: patient_id || world[:patient].id,
      practitioner_id: practitioner_id || world[:practitioner].id,
      service_id: service_id || world[:service].id,
      starts_at:
    } }
  end

  def audit_entries(action, tenant: clinic_a)
    as_tenant(tenant) { AuditEntry.where(action:).order(:id).to_a }
  end

  def appointments(tenant: clinic_a)
    as_tenant(tenant) { Appointment.order(:id).to_a }
  end

  describe "authorization" do
    it "redirects unauthenticated access to sign-in" do
      get "/appointments/new"
      expect(response.headers["Location"]).to end_with("/session/new")
    end
  end

  describe "GET /appointments/new" do
    before do
      world
      sign_in_as "reception"
    end

    it "renders the booking form with slot-link prefills applied" do
      get "/appointments/new", params: { starts_at: "2026-07-15T14:00",
                                         practitioner_id: world[:practitioner].id }
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('value="2026-07-15T14:00"')
      expect(response.body).to include(
        %(<option selected="selected" value="#{world[:practitioner].id}")
      )
    end

    it "offers only bookable practitioners in the select" do
      desk = as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "reception") }
      get "/appointments/new"
      expect(response.body).not_to include(%(value="#{desk.id}">#{desk.email_address}))
    end

    # Review finding (PR #37): a prefill the select can't honour (stale
    # calendar tab, practitioner deactivated since) must never fall through
    # to the browser's default of the first option — that books someone else.
    it "selects nobody and says so when the prefilled practitioner isn't bookable" do
      former = as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "practitioner") }
      get "/appointments/new", params: { starts_at: "2026-07-15T14:00", practitioner_id: former.id }

      expect(response).to have_http_status(:ok)
      select = Nokogiri::HTML(response.body).at_css("#appointment_practitioner_id")
      expect(select.css("option[selected]")).to be_empty
      expect(select.css("option").first["value"]).to eq(""),
        "a blank prompt must lead so an unmatched prefill defaults to nobody"
      expect(select.css("option").first.text).to eq("Choose a practitioner")
      expect(Nokogiri::HTML(response.body).text).to include("That practitioner can't take new bookings")
    end

    it "shows no warning on a plain visit without a prefill" do
      get "/appointments/new"
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).text).not_to include("can't take new bookings")
    end
  end

  # Guide 8.7: an encumbered ex-practitioner stays reachable on the calendar,
  # but the booking form's select stays strictly bookable, and their existing
  # appointments remain fully workable (show/reschedule/cancel) so staff can
  # resolve the work list.
  describe "deactivated-but-encumbered practitioners (guide 8.7)" do
    let(:zone) { ActiveSupport::TimeZone["America/Toronto"] }
    let(:tomorrow_10am) { zone.parse("#{Date.current + 1} 10:00") }
    let!(:appointment) do
      world
      book!(world, tenant: clinic_a, starts_at: tomorrow_10am)
    end

    before do
      as_tenant(clinic_a) do
        world[:practitioner].update!(deactivated_at: Time.current)
        world[:practitioner].resource.update!(deactivated_at: Time.current)
      end
      sign_in_as "reception"
    end

    it "never offers them in the booking form's practitioner select" do
      get "/appointments/new"
      expect(response.body).not_to include(
        %(value="#{world[:practitioner].id}">#{world[:practitioner].email_address})
      ), "encumbered keeps them on the calendar, never on the booking form"
    end

    it "refuses a crafted create naming them" do
      post_create(world, starts_at: "#{Date.current + 2}T10:00")
      expect(response).to have_http_status(:not_found)
    end

    it "keeps their existing appointments workable: show, reschedule, cancel" do
      get "/appointments/#{appointment.id}"
      expect(response).to have_http_status(:ok)

      patch "/appointments/#{appointment.id}",
            params: { appointment: { starts_at: "#{Date.current + 2}T11:00" } }
      expect(response).to redirect_to("http://app.openvisit.ca/appointments/#{appointment.id}"),
        "rescheduling resolves conflicts on the work list — it must keep working"
      expect(appointment.reload.starts_at).to eq(zone.parse("#{Date.current + 2} 11:00"))

      post "/appointments/#{appointment.id}/cancel"
      expect(appointment.reload.status).to eq("cancelled")
    end

    # Review finding (PR #37): resolving the LAST future appointment drops
    # the ex-practitioner off User.calendar_roster, so a calendar link still
    # carrying their id 404s. Links out of the work list must land on a
    # calendar that renders. A bookable colleague keeps the calendar
    # non-empty (an empty roster is a separate, pre-existing 404).
    describe "links back to the calendar once nothing needs attention" do
      before do
        as_tenant(clinic_a) do
          colleague = create(:user, tenant: clinic_a, role: "practitioner")
          create(:resource, tenant: clinic_a, user: colleague)
        end
      end

      def back_to_calendar_href
        Nokogiri::HTML(response.body).css("a").find { |a| a.text.strip == "Back to calendar" }["href"]
      end

      it "cancelling their last appointment returns to a calendar that renders" do
        post "/appointments/#{appointment.id}/cancel"

        expect(response).to redirect_to(
          "http://app.openvisit.ca/calendar?date=#{(Date.current + 1).iso8601}"
        ), "an off-roster practitioner_id would 404 the redirect"
        follow_redirect!
        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Appointment cancelled")
      end

      it "the show page's calendar link keeps them while encumbered and drops them after" do
        get "/appointments/#{appointment.id}"
        expect(back_to_calendar_href).to include("practitioner_id=#{world[:practitioner].id}"),
          "still on the roster — the link must land on their column"

        as_tenant(clinic_a) { appointment.cancel! }
        get "/appointments/#{appointment.id}"
        href = back_to_calendar_href
        expect(href).not_to include("practitioner_id=")
        get href
        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "POST /appointments (create)" do
    before do
      world
      sign_in_as "reception"
    end

    it "books via Appointment.book!, storing the location-zone instant, snapshots, buffer and audit" do
      post_create(world, starts_at: "2026-07-15T14:00") # EDT → 18:00Z

      appointment = appointments.sole
      expect(appointment.starts_at).to eq(Time.utc(2026, 7, 15, 18))
      expect(appointment.ends_at).to eq(Time.utc(2026, 7, 15, 19))

      as_tenant(clinic_a) do
        line = appointment.line_items.sole
        expect(line.duration_minutes).to eq(60)
        expect(line.price_cents).to eq(7_500)
        # Reservation spans service + buffer — the constraint must see buffers.
        reservation = appointment.reservations.sole
        expect(reservation.ends_at).to eq(Time.utc(2026, 7, 15, 19, 15))
      end

      expect(response).to redirect_to(
        "http://app.openvisit.ca/calendar?date=2026-07-15&practitioner_id=#{world[:practitioner].id}"
      )

      entry = audit_entries("appointment.created").sole
      expect(entry.subject_id).to eq(appointment.id)
      expect(entry.metadata).to eq(
        "starts_at" => "2026-07-15T18:00:00Z",
        "practitioner_id" => world[:practitioner].id,
        "service_id" => world[:service].id
      )
      expect(entry.metadata.to_s).not_to include("Booker"),
        "audit metadata must never carry a patient name"
    end

    it "resolves duration/price through practitioner overrides at booking time" do
      as_tenant(clinic_a) do
        create(:practitioner_service, tenant: clinic_a, service: world[:service],
               user: world[:practitioner], duration_minutes: 45, price_cents: 9_000)
      end

      post_create(world, starts_at: "2026-07-15T14:00")

      as_tenant(clinic_a) do
        line = appointments.sole.line_items.sole
        expect(line.duration_minutes).to eq(45)
        expect(line.price_cents).to eq(9_000)
      end
    end

    # The single highest-value time spec in the phase: 09:00 local on the
    # fall-back day is EST (2 a.m. already happened) → 14:00Z, not 13:00Z.
    it "parses the DST-ambiguous fall-back morning in the location's zone" do
      post_create(world, starts_at: "2026-11-01T09:00")
      expect(appointments.sole.starts_at).to eq(Time.utc(2026, 11, 1, 14))
    end

    it "parses in the LOCATION's zone, not a constant (Vancouver books 3 hours later in UTC)" do
      world_b = build_world(clinic_b, time_zone: "America/Vancouver")
      sign_in_as "reception", tenant: clinic_b

      post_create(world_b, starts_at: "2026-07-15T14:00") # PDT → 21:00Z
      expect(appointments(tenant: clinic_b).sole.starts_at).to eq(Time.utc(2026, 7, 15, 21))
    end

    it "re-renders 422 with a usable error on Conflict, persisting nothing" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18))

      post_create(world, starts_at: "2026-07-15T14:30")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("conflicts with an existing booking")
      # The form re-renders intact — the submitted time survives.
      expect(response.body).to include('value="2026-07-15T14:30"')
      expect(appointments.length).to eq(1)
      # The setup booking went through the model layer (no actor, no audit);
      # the failed POST must not add an entry either.
      expect(audit_entries("appointment.created")).to be_empty
    end

    it "re-renders 422 asking for a practitioner when none was chosen, persisting nothing" do
      post_create(world, starts_at: "2026-07-15T14:00", practitioner_id: "")

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("Choose a practitioner.")
      expect(response.body).to include('value="2026-07-15T14:00"'), "the submitted time survives"
      expect(appointments).to be_empty
      expect(audit_entries("appointment.created")).to be_empty
    end

    it "re-renders 422 when the time is blank or unparseable, persisting nothing" do
      post_create(world, starts_at: "")
      expect(response).to have_http_status(:unprocessable_entity)

      post_create(world, starts_at: "not-a-time")
      expect(response).to have_http_status(:unprocessable_entity)

      expect(appointments).to be_empty
      expect(audit_entries("appointment.created")).to be_empty
    end

    it "supports cancel-then-rebook of the same slot end-to-end" do
      post_create(world, starts_at: "2026-07-15T14:00")
      first = appointments.sole

      post "/appointments/#{first.id}/cancel"
      post_create(world, starts_at: "2026-07-15T14:00")

      expect(response).to have_http_status(:redirect)
      expect(appointments.map(&:status)).to eq(%w[cancelled booked])
    end

    describe "cross-tenant and out-of-scope ids 404 (RLS/scoping makes them unfindable)" do
      let(:world_b) { build_world(clinic_b, time_zone: "America/Vancouver") }

      it "404s a foreign patient_id" do
        post_create(world, starts_at: "2026-07-15T14:00", patient_id: world_b[:patient].id)
        expect(response).to have_http_status(:not_found)
        expect(appointments).to be_empty
      end

      it "404s a soft-deleted patient_id" do
        as_tenant(clinic_a) { world[:patient].soft_delete! }
        post_create(world, starts_at: "2026-07-15T14:00")
        expect(response).to have_http_status(:not_found)
        expect(appointments).to be_empty
      end

      it "404s a foreign service_id" do
        post_create(world, starts_at: "2026-07-15T14:00", service_id: world_b[:service].id)
        expect(response).to have_http_status(:not_found)
      end

      it "404s a foreign practitioner_id" do
        post_create(world, starts_at: "2026-07-15T14:00", practitioner_id: world_b[:practitioner].id)
        expect(response).to have_http_status(:not_found)
      end

      it "404s a non-bookable practitioner_id (no active practitioner resource)" do
        desk = as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "reception") }
        post_create(world, starts_at: "2026-07-15T14:00", practitioner_id: desk.id)
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "GET /appointments/:id (show)" do
    before do
      world
      sign_in_as "reception"
    end

    let!(:appointment) { book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18)) }

    it "renders patient, service, snapshotted price/duration, buffer and status, and audits the view" do
      get "/appointments/#{appointment.id}"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Booker Prime")
      service_name = as_tenant(clinic_a) { world[:service].name }
      expect(response.body).to include(service_name)
      expect(response.body).to include("$75.00")
      expect(response.body).to include("60")   # duration minutes
      expect(response.body).to include("15")   # buffer minutes
      expect(response.body).to include("booked")

      entry = audit_entries("appointment.viewed").sole
      expect(entry.subject_id).to eq(appointment.id)
    end

    it "renders only legal transition buttons for the current status" do
      get "/appointments/#{appointment.id}"
      expect(response.body).to include("Arrived").and include("Completed")
        .and include("No-show").and include("Cancel")

      as_tenant(clinic_a) { appointment.transition_to!("completed") }
      get "/appointments/#{appointment.id}"
      expect(response.body).not_to include("No-show")
      expect(response.body).not_to include(">Cancel<")
    end

    it "404s a foreign appointment" do
      world_b = build_world(clinic_b, time_zone: "America/Vancouver")
      foreign = book!(world_b, tenant: clinic_b, starts_at: Time.utc(2026, 7, 15, 18))

      get "/appointments/#{foreign.id}"
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /appointments/:id/edit" do
    before do
      world
      sign_in_as "reception"
    end

    let!(:appointment) { book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18)) }

    it "renders the reschedule form prefilled with the local wall-clock time" do
      get "/appointments/#{appointment.id}/edit"
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('value="2026-07-15T14:00"') # 18:00Z in EDT
      # Phase 1 scope: practitioner/service changes are cancel-and-rebook.
      expect(response.body.downcase).to include("cancel and rebook")
    end
  end

  describe "PATCH /appointments/:id (reschedule)" do
    before do
      world
      sign_in_as "reception"
    end

    let!(:appointment) { book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18)) }

    it "reschedules through reschedule!, shifting reservations, and audits old/new times" do
      patch "/appointments/#{appointment.id}",
            params: { appointment: { starts_at: "2026-07-16T10:00" } } # EDT → 14:00Z

      appointment = appointments.sole
      expect(appointment.starts_at).to eq(Time.utc(2026, 7, 16, 14))
      as_tenant(clinic_a) do
        expect(appointment.reservations.sole.ends_at).to eq(Time.utc(2026, 7, 16, 15, 15))
      end
      expect(response).to redirect_to("http://app.openvisit.ca/appointments/#{appointment.id}")

      entry = audit_entries("appointment.rescheduled").sole
      expect(entry.subject_id).to eq(appointment.id)
      expect(entry.metadata).to eq(
        "old_starts_at" => "2026-07-15T18:00:00Z",
        "new_starts_at" => "2026-07-16T14:00:00Z"
      )
    end

    it "re-renders 422 on Conflict without moving the appointment" do
      book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 20),
            patient: as_tenant(clinic_a) { create(:patient, tenant: clinic_a) })

      patch "/appointments/#{appointment.id}",
            params: { appointment: { starts_at: "2026-07-15T16:30" } } # overlaps 20:00Z

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.body).to include("conflicts with an existing booking")
      expect(appointments.first.starts_at).to eq(Time.utc(2026, 7, 15, 18))
      expect(audit_entries("appointment.rescheduled")).to be_empty
    end

    it "422s rescheduling a completed appointment" do
      as_tenant(clinic_a) { appointment.transition_to!("completed") }
      patch "/appointments/#{appointment.id}",
            params: { appointment: { starts_at: "2026-07-16T10:00" } }
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "re-renders 422 on a blank or unparseable time" do
      patch "/appointments/#{appointment.id}", params: { appointment: { starts_at: "" } }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(appointments.sole.starts_at).to eq(Time.utc(2026, 7, 15, 18))
    end
  end

  describe "POST /appointments/:id/cancel" do
    before do
      world
      sign_in_as "reception"
    end

    let!(:appointment) { book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18)) }

    it "cancels, frees the reservation, audits, and returns to the calendar" do
      post "/appointments/#{appointment.id}/cancel"

      expect(appointments.sole.status).to eq("cancelled")
      as_tenant(clinic_a) do
        expect(appointment.reservations.sole.status).to eq("cancelled")
      end
      expect(response).to redirect_to(
        "http://app.openvisit.ca/calendar?date=2026-07-15&practitioner_id=#{world[:practitioner].id}"
      )
      expect(audit_entries("appointment.cancelled").sole.subject_id).to eq(appointment.id)
    end

    it "422s cancelling a completed appointment" do
      as_tenant(clinic_a) { appointment.transition_to!("completed") }
      post "/appointments/#{appointment.id}/cancel"
      expect(response).to have_http_status(:unprocessable_entity)
      expect(audit_entries("appointment.cancelled")).to be_empty
    end
  end

  describe "POST /appointments/:id/transition" do
    before do
      world
      sign_in_as "reception"
    end

    let!(:appointment) { book!(world, tenant: clinic_a, starts_at: Time.utc(2026, 7, 15, 18)) }

    it "progresses booked → arrived → completed with a status_changed audit per step" do
      post "/appointments/#{appointment.id}/transition", params: { to: "arrived" }
      expect(response).to redirect_to("http://app.openvisit.ca/appointments/#{appointment.id}")

      post "/appointments/#{appointment.id}/transition", params: { to: "completed" }
      expect(appointments.sole.status).to eq("completed")

      entries = audit_entries("appointment.status_changed")
      expect(entries.map(&:metadata)).to eq([
        { "from" => "booked", "to" => "arrived" },
        { "from" => "arrived", "to" => "completed" }
      ])
    end

    it "marks a no-show" do
      post "/appointments/#{appointment.id}/transition", params: { to: "no_show" }
      expect(appointments.sole.status).to eq("no_show")
    end

    it "422s an illegal transition and does not audit" do
      as_tenant(clinic_a) { appointment.transition_to!("completed") }
      post "/appointments/#{appointment.id}/transition", params: { to: "arrived" }

      expect(response).to have_http_status(:unprocessable_entity)
      expect(appointments.sole.status).to eq("completed")
      expect(audit_entries("appointment.status_changed")).to be_empty
    end

    it "rejects cancelled through this endpoint — cancel has its own action and audit event" do
      post "/appointments/#{appointment.id}/transition", params: { to: "cancelled" }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(appointments.sole.status).to eq("booked")
    end

    it "422s a garbage target status" do
      post "/appointments/#{appointment.id}/transition", params: { to: "vaporized" }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(appointments.sole.status).to eq("booked")
    end
  end

  describe "GET /appointments/patient_picker" do
    before do
      world
      sign_in_as "reception"
    end

    it "renders search results in the picker frame and audits like a patient search" do
      as_tenant(clinic_a) { create(:patient, tenant: clinic_a, first_name: "Other", last_name: "Person") }

      get "/appointments/patient_picker", params: { q: "Booker" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Booker Prime")
      expect(response.body).not_to include("Other Person")

      entry = audit_entries("patient.searched").sole
      expect(entry.metadata).to eq("result_count" => 1)
      expect(entry.metadata.to_s).not_to include("Booker"),
        "the query string is PHI and must never reach audit metadata"
    end

    it "renders the chosen patient's name and a hidden patient_id bound to the booking form" do
      get "/appointments/patient_picker", params: { patient_id: world[:patient].id }

      expect(response.body).to include("Booker Prime")
      expect(response.body).to include(
        %(type="hidden" name="appointment[patient_id]" value="#{world[:patient].id}")
      )
    end

    it "404s a foreign patient_id" do
      world_b = build_world(clinic_b, time_zone: "America/Vancouver")
      get "/appointments/patient_picker", params: { patient_id: world_b[:patient].id }
      expect(response).to have_http_status(:not_found)
    end

    it "404s a soft-deleted patient_id" do
      as_tenant(clinic_a) { world[:patient].soft_delete! }
      get "/appointments/patient_picker", params: { patient_id: world[:patient].id }
      expect(response).to have_http_status(:not_found)
    end
  end
end
