require "rails_helper"

RSpec.describe Service, type: :model do
  let(:clinic_a) { tenants(:clinic_a) }

  def build_service(**attrs)
    as_tenant(clinic_a) { build(:service, tenant: clinic_a, **attrs) }
  end

  def create_service(**attrs)
    as_tenant(clinic_a) { create(:service, tenant: clinic_a, **attrs) }
  end

  def create_practitioner
    as_tenant(clinic_a) { create(:user, tenant: clinic_a, role: "practitioner") }
  end

  describe "validations" do
    it "is valid with a name, positive duration and price, non-negative buffer" do
      expect(build_service).to be_valid
    end

    it "requires a name" do
      expect(build_service(name: "")).not_to be_valid
    end

    it "rejects zero or negative duration" do
      expect(build_service(duration_minutes: 0)).not_to be_valid
      expect(build_service(duration_minutes: -15)).not_to be_valid
    end

    it "rejects zero or negative price" do
      expect(build_service(price_cents: 0)).not_to be_valid
      expect(build_service(price_cents: -100)).not_to be_valid
    end

    it "allows a zero buffer but rejects a negative one" do
      expect(build_service(buffer_minutes: 0)).to be_valid
      expect(build_service(buffer_minutes: -5)).not_to be_valid
    end
  end

  # Form-boundary dollars over the integer-cents column. The column stays
  # the source of truth; the accessor exists so forms never ask for cents.
  describe "#price_dollars" do
    it "converts dollar input to integer cents" do
      expect(build_service(price_dollars: "50.00").price_cents).to eq(5_000)
    end

    it "parses decimals exactly — no float drift" do
      # The classic trap this accessor must not have: (19.99 * 100).to_i == 1998.
      expect(build_service(price_dollars: "19.99").price_cents).to eq(1_999)
    end

    it "rounds sub-cent input half-up to whole cents" do
      expect(build_service(price_dollars: "10.005").price_cents).to eq(1_001)
    end

    it "treats blank as nil, failing the presence validation" do
      service = build_service(price_dollars: "")
      expect(service.price_cents).to be_nil
      expect(service).not_to be_valid
    end

    it "treats unparseable input as nil, not zero" do
      expect(build_service(price_dollars: "abc").price_cents).to be_nil
    end

    it "reads back the stored cents as dollars" do
      expect(build_service(price_cents: 7_500).price_dollars).to eq(75)
    end
  end

  describe ".active" do
    it "excludes soft-deleted services" do
      keep = create_service
      create_service(deleted_at: Time.current)

      # .to_a inside the block — a lazy relation would load after the tenant
      # context is gone.
      expect(as_tenant(clinic_a) { Service.active.to_a }).to eq([ keep ])
    end
  end

  # Most-specific-wins booking rules (plan §6): service override, else tenant
  # default. Dormant until Phase 2 — the resolver is the deliverable here.
  describe "effective booking rules" do
    it "uses the service override when the column is set" do
      service = build_service(min_lead_time_minutes: 45)
      expect(service.effective_min_lead_time_minutes).to eq(45)
    end

    it "falls through to the tenant default when the column is nil" do
      expect(clinic_a.min_lead_time_minutes).to eq(120)
      expect(clinic_a.booking_horizon_days).to eq(90)
      expect(clinic_a.cancellation_window_hours).to eq(24)
      expect(clinic_a.slot_granularity_minutes).to eq(15)

      service = build_service
      expect(service.effective_min_lead_time_minutes).to eq(120)
      expect(service.effective_booking_horizon_days).to eq(90)
      expect(service.effective_cancellation_window_hours).to eq(24)
      expect(service.effective_slot_granularity_minutes).to eq(15)
    end

    it "never returns nil for any rule — tenant columns are non-null" do
      service = build_service
      Service::BOOKING_RULES.each do |rule|
        expect(service.public_send(:"effective_#{rule}")).not_to be_nil,
          "effective_#{rule} must never be nil"
      end
    end
  end

  # Per-practitioner resolution — the ONE lookup Step 5 snapshots from.
  describe "#duration_minutes_for / #price_cents_for" do
    let(:service) { create_service(duration_minutes: 30, price_cents: 5_000) }
    let(:practitioner) { create_practitioner }

    it "uses the override row's values when set" do
      as_tenant(clinic_a) do
        create(:practitioner_service, tenant: clinic_a, user: practitioner, service:,
               duration_minutes: 45, price_cents: 7_500)

        expect(service.duration_minutes_for(practitioner)).to eq(45)
        expect(service.price_cents_for(practitioner)).to eq(7_500)
      end
    end

    it "falls through per-field when the override row's fields are nil" do
      as_tenant(clinic_a) do
        create(:practitioner_service, tenant: clinic_a, user: practitioner, service:,
               duration_minutes: 45, price_cents: nil)

        expect(service.duration_minutes_for(practitioner)).to eq(45)
        expect(service.price_cents_for(practitioner)).to eq(5_000)
      end
    end

    it "uses the service defaults when no override row exists" do
      as_tenant(clinic_a) do
        expect(service.duration_minutes_for(practitioner)).to eq(30)
        expect(service.price_cents_for(practitioner)).to eq(5_000)
      end
    end
  end
end
