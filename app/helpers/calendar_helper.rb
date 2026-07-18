# Grid math for the staff calendar (guide 6.3): a column is a stack of
# 15-minute rows from 07:00 to 21:00 local. Out-of-hours appointments (the
# DST boundary day has a 23:30 booking) clamp into the visible band — the
# label carries the true time, only the position is clamped.
module CalendarHelper
  CALENDAR_OPENS_AT_MINUTES  = 7 * 60
  CALENDAR_CLOSES_AT_MINUTES = 21 * 60
  SLOT_MINUTES  = 15
  CALENDAR_ROWS = (CALENDAR_CLOSES_AT_MINUTES - CALENDAR_OPENS_AT_MINUTES) / SLOT_MINUTES

  def calendar_row(local_time)
    minutes = local_time.hour * 60 + local_time.min
    ((minutes - CALENDAR_OPENS_AT_MINUTES) / SLOT_MINUTES + 1).clamp(1, CALENDAR_ROWS)
  end

  def calendar_row_span(local_time, duration_minutes)
    start_row = calendar_row(local_time)
    (duration_minutes.to_f / SLOT_MINUTES).ceil.clamp(1, CALENDAR_ROWS - start_row + 1)
  end
end
