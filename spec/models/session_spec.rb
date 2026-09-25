require "rails_helper"

RSpec.describe Session do
  let(:clinic_a) { tenants(:clinic_a) }

  let(:user) { as_tenant(clinic_a) { create(:user) } }

  def create_session(created_at: Time.current, updated_at: created_at)
    as_tenant(clinic_a) do
      user.sessions.create!.tap { |s| s.update_columns(created_at:, updated_at:) }
    end
  end

  describe "#expired?" do
    it "is fresh right after creation" do
      expect(create_session.expired?).to be(false)
    end

    it "is alive just inside the idle window" do
      session = create_session(created_at: 2.hours.ago, updated_at: 29.minutes.ago)
      expect(session.expired?).to be(false)
    end

    it "expires after 30 idle minutes" do
      session = create_session(created_at: 1.hour.ago, updated_at: 31.minutes.ago)
      expect(session.expired?).to be(true)
    end

    it "expires 12 hours after creation even when constantly active" do
      session = create_session(created_at: (12.hours + 1.minute).ago, updated_at: Time.current)
      expect(session.expired?).to be(true)
    end

    it "is alive just inside the absolute window when recently used" do
      session = create_session(created_at: (12.hours - 1.minute).ago, updated_at: Time.current)
      expect(session.expired?).to be(false)
    end
  end
end
