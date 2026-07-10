# A clinic site. Carries the IANA timezone — the reference frame for every
# wall-clock time downstream (appointments, calendar rendering). Timestamps
# stay timestamptz UTC instants; the zone is used only at the edges —
# parsing user-entered wall-clock times and rendering.
class Location < ApplicationRecord
  acts_as_tenant(:tenant)

  validates :name, presence: true
  # IANA identifiers only ("America/Toronto"), never Rails-friendly names or
  # fixed offsets — DST math depends on the real zone database.
  validates :time_zone, inclusion: { in: TZInfo::Timezone.all_identifiers,
                                     message: "must be an IANA timezone identifier" }

  def tz = ActiveSupport::TimeZone[time_zone]
end
