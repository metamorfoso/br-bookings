# Time-bounded specials and one-off discounts layered on top of
# PricingTable (domain §3.8).
#
# Not a rules engine: one flat, predictable row per scenario.
class PricingOverride < ApplicationRecord
  SCOPE_KINDS = %w[lodge room accommodation_type].freeze
  EFFECT_TYPES = %w[percentage_off fixed_price free].freeze

  belongs_to :created_by_admin, class_name: "AdminUser", optional: true

  validates :name, presence: true
  validates :scope_kind, inclusion: { in: SCOPE_KINDS }
  validates :scope_id, presence: true
  validates :date_from, presence: true
  validates :date_to, presence: true
  validates :effect_type, inclusion: { in: EFFECT_TYPES }
  validate :date_range_is_ordered
  validate :effect_value_matches_effect_type

  scope :for_scope, ->(scope_kind, scope_id) {
    where(scope_kind: scope_kind, scope_id: scope_id)
  }

  scope :active_on, ->(date) {
    where(active: true)
      .where(date_from: ..date)
      .where("date_to >= ?", date)
  }

  # `percentage_off` needs a percentage in (0, 100]; `fixed_price` needs a
  # price; `free` needs neither (domain §3.8).
  def effect_value_matches_effect_type
    case effect_type
    when "percentage_off"
      if effect_value.nil?
        errors.add(:effect_value, "is required for a percentage_off override")
      elsif effect_value <= 0 || effect_value > 100
        errors.add(:effect_value, "must be greater than 0 and at most 100")
      end
    when "fixed_price"
      if effect_value.nil?
        errors.add(:effect_value, "is required for a fixed_price override")
      elsif effect_value < 0
        errors.add(:effect_value, "must not be negative")
      end
    when "free"
      # effect_value is ignored for a free override.
    end
  end

  private

  def date_range_is_ordered
    return if date_from.blank? || date_to.blank?
    return if date_to >= date_from

    errors.add(:date_to, "must be on or after date_from")
  end
end
