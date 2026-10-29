module Staff
  # Manual booking flow (guide 7.2) — staff create, reschedule, cancel and
  # progress appointments. Open to all staff roles, like every booking
  # surface. All the hard guarantees already exist below this controller:
  # Appointment.book!/reschedule! own snapshots and conflicts, the exclusion
  # constraint owns overlap. Every wall-clock time from the form is parsed in
  # the LOCATION's zone — the server's zone must not exist in this codebase's
  # vocabulary.
  class AppointmentsController < BaseController
    CONFLICT_MESSAGE           = "That time conflicts with an existing booking for this practitioner."
    TIME_MESSAGE               = "Enter a valid date and time."
    PRACTITIONER_MESSAGE       = "Choose a practitioner."
    UNBOOKABLE_PREFILL_MESSAGE = "That practitioner can't take new bookings — choose another."
    # Progressions only — cancelled goes through the dedicated cancel action
    # so it always carries the appointment.cancelled audit event.
    STATUS_PROGRESSIONS = %w[arrived completed no_show].freeze

    before_action :set_location
    helper_method :calendar_path_for
    before_action :set_appointment, only: %i[ show edit update cancel transition ]

    def new
      @starts_at_param = params[:starts_at]
      @practitioner_id = params[:practitioner_id]
      load_form_collections
      # A stale calendar link (practitioner since deactivated or removed from
      # booking) must say so rather than leave the select looking unchosen.
      if @practitioner_id.present? && !@practitioners.exists?(@practitioner_id)
        flash.now[:alert] = UNBOOKABLE_PREFILL_MESSAGE
      end
    end

    def create
      # Prefill params come from calendar links but are still user input —
      # every id resolves through a scoped, state-aware finder (404 on
      # foreign/retired/non-bookable), never trusted into book! blind.
      # A blank practitioner is the form's prompt left unchosen — a form
      # error, not a 404. A present-but-unbookable id still 404s.
      @patient      = Patient.active.find(booking_params[:patient_id])
      @practitioner = User.bookable.find(booking_params[:practitioner_id]) if booking_params[:practitioner_id].present?
      @service      = Service.active.find(booking_params[:service_id])
      starts_at     = parse_local_time(booking_params[:starts_at], @location.tz)
      unless @practitioner && starts_at
        return render_booking_form(:new, practitioner_error: (PRACTITIONER_MESSAGE unless @practitioner),
                                         time_error: (TIME_MESSAGE unless starts_at))
      end

      appointment = Appointment.book!(patient: @patient, practitioner: @practitioner,
                                      service: @service, starts_at:, location: @location)
      Audit.record(actor: Current.user, action: "appointment.created", subject: appointment,
                   metadata: { starts_at: appointment.starts_at.utc.iso8601,
                               practitioner_id: @practitioner.id, service_id: @service.id })
      redirect_to calendar_path(date: local_date(appointment), practitioner_id: @practitioner.id),
                  notice: "Appointment booked."
    rescue Appointment::Conflict
      render_booking_form(:new, time_error: CONFLICT_MESSAGE)
    end

    def show
      prepare_show
      Audit.record(actor: Current.user, action: "appointment.viewed", subject: @appointment)
    end

    def edit
      @starts_at_param = @appointment.starts_at.in_time_zone(@appointment.location.tz)
                                     .strftime("%Y-%m-%dT%H:%M")
    end

    def update
      new_starts_at = parse_local_time(reschedule_params[:starts_at], @appointment.location.tz)
      return render_reschedule_form(TIME_MESSAGE) unless new_starts_at

      old_starts_at = @appointment.starts_at.utc.iso8601
      @appointment.reschedule!(new_starts_at)
      Audit.record(actor: Current.user, action: "appointment.rescheduled", subject: @appointment,
                   metadata: { old_starts_at:, new_starts_at: @appointment.starts_at.utc.iso8601 })
      redirect_to appointment_path(@appointment), notice: "Appointment rescheduled."
    rescue Appointment::Conflict
      render_reschedule_form(CONFLICT_MESSAGE)
    rescue Appointment::InvalidTransition => e
      render_reschedule_form("Cannot reschedule: #{e.message.sub(/\Acannot reschedule /, '')}")
    end

    def cancel
      @appointment.cancel!
      Audit.record(actor: Current.user, action: "appointment.cancelled", subject: @appointment)
      redirect_to calendar_path_for(@appointment), notice: "Appointment cancelled — the slot is free."
    rescue Appointment::InvalidTransition
      render_show_error("A #{@appointment.status} appointment cannot be cancelled.")
    end

    def transition
      to   = params[:to].to_s
      from = @appointment.status
      raise Appointment::InvalidTransition, "#{from} → #{to}" unless STATUS_PROGRESSIONS.include?(to)

      @appointment.transition_to!(to)
      Audit.record(actor: Current.user, action: "appointment.status_changed", subject: @appointment,
                   metadata: { from:, to: })
      redirect_to appointment_path(@appointment), notice: "Status updated."
    rescue Appointment::InvalidTransition
      render_show_error("That status change isn't allowed from #{@appointment.status}.")
    end

    # Patient picker frame (guide 7.3): search + choose, server-rendered.
    # The chosen patient becomes a hidden field bound to the booking form via
    # the input's form attribute (the frame lives outside the <form>).
    def patient_picker
      @picked_patient = Patient.active.find(params[:patient_id]) if params[:patient_id].present?
      if params[:q].present?
        @results = Patient.search(params[:q])
        # Same trace as the roster search — result_count only, the query
        # string is PHI.
        Audit.record(actor: Current.user, action: "patient.searched",
                     metadata: { result_count: @results.length })
      end
      render partial: "patient_picker",
             locals: { patient: @picked_patient, results: @results, q: params[:q] }
    end

    private

    def set_location
      @location = Location.order(:id).first # single-location UI, same as the calendar
      # A new clinic (tenants:bootstrap) has none yet: guide it through setup
      # instead of a 404 (Phase 2 Step 1).
      redirect_to setup_path, alert: "Finish setting up your clinic first." unless @location
    end

    # Plain find: show renders any status (cancelled rows are history); the
    # mutating actions refuse illegal states via the model's own guards.
    def set_appointment
      @appointment = Appointment.find(params[:id])
    end

    def booking_params
      params.expect(appointment: %i[ patient_id practitioner_id service_id starts_at ])
    end

    def reschedule_params
      params.expect(appointment: %i[ starts_at ])
    end

    # datetime-local submits no timezone — that's the point. Rails' tz.parse
    # picks the FIRST occurrence of a fall-back-ambiguous wall time
    # (accepted: guide 7 gotchas); a garbage string is a form error, not a 500.
    def parse_local_time(raw, zone)
      return nil if raw.blank?
      zone.parse(raw)
    rescue ArgumentError
      nil
    end

    def local_date(appointment)
      appointment.starts_at.in_time_zone(appointment.location.tz).to_date.iso8601
    end

    # The appointment's day on its practitioner's column — but only while
    # they're on the roster. Resolving an ex-practitioner's last future
    # appointment drops them off User.calendar_roster, and a link still
    # carrying their id would 404; the calendar's default column renders.
    def calendar_path_for(appointment)
      practitioner = appointment.practitioner
      if practitioner && User.calendar_roster.exists?(practitioner.id)
        calendar_path(date: local_date(appointment), practitioner_id: practitioner.id)
      else
        calendar_path(date: local_date(appointment))
      end
    end

    def load_form_collections
      @practitioners = User.bookable.order(:id)
      @services      = Service.active.order(:name)
    end

    def render_booking_form(template, time_error: nil, practitioner_error: nil)
      @time_error         = time_error
      @practitioner_error = practitioner_error
      @starts_at_param = booking_params[:starts_at]
      @practitioner_id = booking_params[:practitioner_id]
      @service_id      = booking_params[:service_id]
      load_form_collections
      render template, status: :unprocessable_entity
    end

    def render_reschedule_form(message)
      @time_error      = message
      @starts_at_param = reschedule_params[:starts_at]
      render :edit, status: :unprocessable_entity
    end

    def render_show_error(message)
      flash.now[:alert] = message
      prepare_show
      # The re-rendered page shows patient data — audited like the show action.
      Audit.record(actor: Current.user, action: "appointment.viewed", subject: @appointment)
      render :show, status: :unprocessable_entity
    end

    def prepare_show
      @line = @appointment.line_items.min_by(&:position)
      reservation = @appointment.reservations.first
      @buffer_minutes = reservation ? ((reservation.ends_at - @appointment.ends_at) / 60).round : 0
      @zone = @appointment.location.tz
    end
  end
end
