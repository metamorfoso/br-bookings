# Base price table (domain §3.7). Defines what a booking costs *before* any
# member tier discount and any specials/overrides.
#
# `scope_kind` and the price basis are orthogonal axes:
#
#   scope_kind — *which entity* the table prices (room / lodge /
#                accommodation_type)
#   cells key  — *at what granularity* the rate applies (bed / room / lodge)
class PricingTable < ApplicationRecord
  SCOPE_KINDS = %w[room lodge accommodation_type].freeze
  PRICE_BASES = %w[bed room lodge].freeze
  NIGHT_TYPES = %w[weekday saturday].freeze

  # Specificity weights: room beats lodge beats accommodation_type (domain §3.7).
  SCOPE_SPECIFICITY = {
    "room" => 3,
    "lodge" => 2,
    "accommodation_type" => 1
  }.freeze

  has_many :policies, dependent: :nullify

  validates :name, presence: true
  validates :scope_kind, inclusion: { in: SCOPE_KINDS }
  validates :scope_id, presence: true
  validates :valid_from, presence: true
  validate :valid_to_not_before_valid_from

  scope :for_scope, ->(scope_kind, scope_id) {
    where(scope_kind: scope_kind, scope_id: scope_id)
  }

  # The entity this table prices.
  def scope_entity
    case scope_kind
    when "room" then Room.find_by(id: scope_id)
    when "lodge" then Lodge.find_by(id: scope_id)
    when "accommodation_type" then AccommodationType.find_by(id: scope_id)
    end
  end

  scope :active_on, ->(date) {
    where(active: true)
      .where(valid_from: ..date)
      .where("valid_to IS NULL OR valid_to >= ?", date)
  }

  # The specificity ordering from domain §3.7, written out longhand because
  # the expression cannot reference an aliased column.
  scope :by_specificity, -> {
    order(
      Arel.sql(<<~SQL.squish),
        CASE scope_kind
          WHEN 'room' THEN 3
          WHEN 'lodge' THEN 2
          WHEN 'accommodation_type' THEN 1
        END DESC,
        valid_from DESC
      SQL
      id: :desc
    )
  }

  # The rates for one price basis: a hash of night_type => rate.
  # A basis with no entry in `cells` is *not priceable* (domain §3.7).
  def cells_for(basis)
    cells = self[:cells]
    return {} unless cells.is_a?(Hash)

    section = cells[basis.to_s]
    return {} unless section.is_a?(Hash)

    section
  end

  # The rate for one (basis, night_type) pair, or nil when the combination
  # is not configured.
  def rate_for(basis, night_type)
    cells_for(basis)[night_type.to_s]
  end

  def priceable?(basis)
    cells_for(basis).keys.any?
  end

  private

  def valid_to_not_before_valid_from
    return if valid_to.blank? || valid_from.blank?
    return if valid_to >= valid_from

    errors.add(:valid_to, "must be on or after valid_from")
  end
end
