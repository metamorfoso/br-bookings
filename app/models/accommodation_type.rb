# A category of stay (domain §3.2). Seeded with `catered` and
# `self_catered`; the model is not closed to more codes.
class AccommodationType < ApplicationRecord
  has_many :lodge_accommodation_types, dependent: :destroy
  has_many :lodges, through: :lodge_accommodation_types
  has_many :rooms, dependent: :restrict_with_error
  has_many :pricing_tables, -> { where(scope_kind: "accommodation_type") },
           class_name: "PricingTable", foreign_key: :scope_id, inverse_of: false
  has_many :pricing_overrides, -> { where(scope_kind: "accommodation_type") },
           class_name: "PricingOverride", foreign_key: :scope_id, inverse_of: false
  has_many :member_discounts, dependent: :destroy
  has_many :cancellation_policy_rules, dependent: :destroy

  validates :code, presence: true, uniqueness: true
  validates :label, presence: true
end
