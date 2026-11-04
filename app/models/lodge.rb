# A bookable property belonging to the club (domain §3.1).
class Lodge < ApplicationRecord
  has_many :rooms, dependent: :destroy
  has_many :lodge_accommodation_types, dependent: :destroy
  has_many :accommodation_types, through: :lodge_accommodation_types
  has_many :pricing_tables, -> { where(scope_kind: "lodge") },
           class_name: "PricingTable", foreign_key: :scope_id, inverse_of: false
  has_many :pricing_overrides, -> { where(scope_kind: "lodge") },
           class_name: "PricingOverride", foreign_key: :scope_id, inverse_of: false
  has_many :member_discounts, dependent: :destroy
  has_many :cancellation_policy_rules, dependent: :destroy
  has_many :policies, -> { where(target_kind: "lodge") },
           class_name: "Policy", foreign_key: :target_id, inverse_of: false,
           dependent: :destroy

  validates :name, presence: true
  validates :name, uniqueness: { case_sensitive: false }
end
