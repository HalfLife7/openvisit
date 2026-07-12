# The price/duration snapshot taken at booking time (plan §6): a later price
# change must never retroactively alter a booked appointment. The service ref
# is lineage only — never re-read for pricing. Phase 1 books exactly one line
# item; the shape already fits add-ons (Phase 4).
class AppointmentLineItem < ApplicationRecord
  acts_as_tenant(:tenant)
  belongs_to :appointment
  belongs_to :service

  validates :duration_minutes, :price_cents, numericality: { greater_than: 0 }
  validates :position, numericality: { greater_than_or_equal_to: 0 }
end
