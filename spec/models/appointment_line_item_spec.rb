require "rails_helper"

# AppointmentLineItem (Phase 1 Step 5): the price/duration SNAPSHOT taken at
# booking time. It points at the service row for lineage but is never re-read
# for pricing — snapshot semantics live in appointment_spec.rb; this file
# covers the row's own validity.
RSpec.describe AppointmentLineItem, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def build_line_item(**overrides)
    as_tenant(clinic_a) do
      patient     = create(:patient, tenant: clinic_a)
      location    = create(:location, tenant: clinic_a)
      appointment = create(:appointment, tenant: clinic_a, patient:, location:)
      service     = create(:service, tenant: clinic_a)
      build(:appointment_line_item, tenant: clinic_a, appointment:, service:, **overrides)
    end
  end

  it "persists a valid snapshot line item" do
    line_item = build_line_item
    as_tenant(clinic_a) { line_item.save! }
    expect(line_item).to be_persisted
  end

  it "requires a positive duration snapshot" do
    as_tenant(clinic_a) do
      expect(build_line_item(duration_minutes: nil)).not_to be_valid
      expect(build_line_item(duration_minutes: 0)).not_to be_valid
      expect(build_line_item(duration_minutes: -15)).not_to be_valid
    end
  end

  it "requires a positive price snapshot" do
    as_tenant(clinic_a) do
      expect(build_line_item(price_cents: nil)).not_to be_valid
      expect(build_line_item(price_cents: 0)).not_to be_valid
      expect(build_line_item(price_cents: -5_000)).not_to be_valid
    end
  end

  it "requires a non-negative position" do
    as_tenant(clinic_a) do
      expect(build_line_item(position: nil)).not_to be_valid
      expect(build_line_item(position: -1)).not_to be_valid
      expect(build_line_item(position: 0)).to be_valid
    end
  end
end
