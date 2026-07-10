require "rails_helper"

RSpec.describe Location, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def build_location(**attrs)
    as_tenant(clinic_a) { build(:location, tenant: clinic_a, **attrs) }
  end

  it "is valid with a name and an IANA timezone identifier" do
    expect(build_location(time_zone: "America/Toronto")).to be_valid
  end

  it "requires a name" do
    expect(build_location(name: "")).not_to be_valid
  end

  # Only real IANA identifiers — Rails-friendly names and abbreviations
  # carry no DST rules and must be rejected at the door.
  it "rejects non-IANA timezone values" do
    [ "EST", "Eastern Time (US & Canada)", "not-a-zone", "" ].each do |bad|
      location = build_location(time_zone: bad)
      expect(location).not_to be_valid, "#{bad.inspect} must not validate"
      expect(location.errors[:time_zone]).to include("must be an IANA timezone identifier")
    end
  end

  it "exposes the zone as an ActiveSupport::TimeZone via #tz" do
    tz = build_location(time_zone: "America/Vancouver").tz
    expect(tz).to be_a(ActiveSupport::TimeZone)
    expect(tz.tzinfo.identifier).to eq("America/Vancouver")
  end
end
