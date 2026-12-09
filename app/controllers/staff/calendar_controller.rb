module Staff
  # Read-only per-practitioner calendar (guide 6.2). Everything renders in
  # the LOCATION's timezone — a "day" is the location's civil day (23/24/25
  # hours across DST), always built via the zone, never date ± 24.hours.
  # Open to all staff roles, like every booking surface.
  class CalendarController < BaseController
    def show
      @location = Location.order(:id).first # single-location UI; a location param arrives with multi-location UX
      # calendar_roster = bookable OR deactivated-but-encumbered (guide 8.7):
      # future appointments are kept on deactivation, so an ex-practitioner
      # stays reachable here until their work list is resolved. Booking
      # surfaces stay strictly User.bookable.
      @practitioners = User.calendar_roster.order(:id)
      # A new clinic (tenants:bootstrap) has neither yet: guide it through
      # setup instead of a 404 (Phase 2 Step 1).
      if @location.nil? || @practitioners.none?
        return redirect_to setup_path, alert: "Finish setting up your clinic first."
      end
      @practitioner  = @practitioners.find(params[:practitioner_id] || @practitioners.first.id)
      # A rostered column may be non-bookable (encumbered ex-practitioner, or
      # removed from booking). Its slots must not link to the booking form,
      # whose select is strictly User.bookable and could not honour them.
      @bookable = User.bookable.exists?(@practitioner.id)
      @view = params[:view] == "week" ? "week" : "day"
      @zone = @location.tz
      @date = params[:date] ? Date.iso8601(params[:date]) : Time.current.in_time_zone(@zone).to_date
      # beginning_of_week on a Date is zone-independent (dates are civil).
      @days = @view == "week" ? (@date.beginning_of_week..@date.beginning_of_week + 6).to_a : [ @date ]
      range = @view == "week" ? week_range(@date, @zone) : day_range(@date, @zone)

      # No .active here: a rostered ex-practitioner's resource is deactivated
      # (the 8.7 cascade), but this read-only surface must still render their
      # schedule. @practitioner already passed the roster scope above.
      resource = Resource.practitioner.find_by!(user: @practitioner)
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
