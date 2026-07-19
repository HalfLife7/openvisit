module Staff
  # Read-only per-practitioner calendar (guide 6.2). Everything renders in
  # the LOCATION's timezone — a "day" is the location's civil day (23/24/25
  # hours across DST), always built via the zone, never date ± 24.hours.
  # Open to all staff roles, like every booking surface.
  class CalendarController < BaseController
    def show
      @location = Location.first! # Phase 1: single-location UI; a location param arrives with multi-location UX
      # .practitioner mirrors Appointment.book!'s bookability check — when
      # non-practitioner resource kinds arrive, their users must not appear
      # on the calendar roster.
      @practitioners = User.active.joins(:resource).merge(Resource.active.practitioner).order(:id)
      @practitioner  = @practitioners.find(params[:practitioner_id] || @practitioners.first!.id)
      @view = params[:view] == "week" ? "week" : "day"
      @zone = @location.tz
      @date = params[:date] ? Date.iso8601(params[:date]) : Time.current.in_time_zone(@zone).to_date
      # beginning_of_week on a Date is zone-independent (dates are civil).
      @days = @view == "week" ? (@date.beginning_of_week..@date.beginning_of_week + 6).to_a : [ @date ]
      range = @view == "week" ? week_range(@date, @zone) : day_range(@date, @zone)

      resource = Resource.active.practitioner.find_by!(user: @practitioner)
      reservations = resource.reservations
        .where.not(status: "cancelled")
        .where("starts_at < ? AND ends_at > ?", range.last, range.first)
        .includes(appointment: [ :patient, { line_items: :service } ])
        .order(:starts_at)
      # Columns are civil days: an appointment belongs to the local day it
      # STARTS on (the fall-back boundary case lands on the 25-hour day).
      @reservations_by_day = reservations.group_by { |r| r.starts_at.in_time_zone(@zone).to_date }

      # The calendar lists patient names — a read of patient data, audited
      # like any other (metadata: ids and dates only, never PHI).
      Audit.record(actor: Current.user, action: "calendar.viewed",
                   metadata: { date: @date.iso8601, view: @view, practitioner_id: @practitioner.id })
    rescue Date::Error
      redirect_to calendar_path, alert: "Invalid date."
    end

    private

    # The location's civil day — zone-aware arithmetic lands on the next
    # local midnight whether the day has 23, 24, or 25 hours.
    def day_range(date, zone)
      start = zone.local(date.year, date.month, date.day)
      start...(start + 1.day)
    end

    def week_range(date, zone)
      monday = date.beginning_of_week
      day_range(monday, zone).first...day_range(monday + 6, zone).last
    end
  end
end
