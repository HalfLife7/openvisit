class Tenant < ApplicationRecord
  validates :name, presence: true
  validates :subdomain, presence: true, uniqueness: true,
    format: { with: /\A[a-z0-9]+(?:-[a-z0-9]+)*\z/, message: "lowercase letters, numbers, hyphens" }
  RESERVED = %w[www app api admin mail booking assets].freeze
  validate { errors.add(:subdomain, "is reserved") if RESERVED.include?(subdomain) }
end
