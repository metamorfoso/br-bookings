# Time-bounded specials and one-off discounts layered on top of
# PricingTable (domain §3.8).
#
# Not a rules engine: one flat, predictable row per scenario.
class PricingOverride < ApplicationRecord
  SCOPE_KINDS = %w[room lodge accommodation_type].freeze
  EFFECT_TYPES = %w[percentage_off fixed_price free].freeze

  # Specificity weights for the precedence ordering: lodge beats
  # accommodation_type (domain §3.8).
  SCOPE_SPECIFICITY = {
    "room" => 3,
    "lodge" => 2,
    "accommodation_type" => 1
  }.freeze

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

  scope :for_booking_scopes, ->(booking) {
    clauses = [ "(scope_kind = 'lodge' AND scope_id = :lodge_id)" ]
    params = { lodge_id: booking.lodge_id }
    if booking.product&.room? && booking.room_id.present?
      clauses << "(scope_kind = 'room' AND scope_id = :room_id)"
      params[:room_id] = booking.room_id
    end
    if booking.accommodation_type_id.present?
      clauses << "(scope_kind = 'accommodation_type' AND scope_id = :type_id)"
      params[:type_id] = booking.accommodation_type_id
    end
    where(clauses.join(" OR "), params)
  }

  scope :active_on, ->(date) {
    where(active: true)
      .where(date_from: ..date)
      .where("date_to >= ?", date)
  }

  # The precedence ordering from domain §3.8: higher priority first, then
  # the more specific scope, then the most recently created. The scope
  # expression is written out longhand because it cannot reference an
  # aliased column. Overrides that tie on every key are ordered by id so
  # the result is deterministic.
  #
  # Matches *stack* in this order (decision D1 in
  # architecture/06-pricing-services-plan.md); the ordering does not select
  # a single winner.
  scope :by_precedence, -> {
    order(
      Arel.sql(<<~SQL.squish),
        priority DESC,
        CASE scope_kind
          WHEN 'room' THEN 3
          WHEN 'lodge' THEN 2
          WHEN 'accommodation_type' THEN 1
        END DESC,
        created_at DESC
      SQL
      id: :desc
    )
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
