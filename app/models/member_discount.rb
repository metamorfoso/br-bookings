# Discount tier rules (domain §3.14). Configurable by admin; seeded with
# system defaults.
#
# Credit ranges are half-open: a tier covers [min_credits, max_credits).
# `min_credits` is inclusive, `max_credits` is exclusive.
class MemberDiscount < ApplicationRecord
  NON_MEMBER_CODE = "non_member".freeze
  MEMBER_ZERO_CODE = "member_zero".freeze

  belongs_to :lodge, optional: true
  belongs_to :accommodation_type, optional: true

  validates :code, presence: true, uniqueness: true
  validates :display_name, presence: true
  validates :min_credits, numericality: { greater_than_or_equal_to: 0 }
  validates :percentage, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  validates :valid_from, presence: true
  validate :credit_range_is_ordered
  validate :valid_to_not_before_valid_from

  scope :active_on, ->(date) {
    where(active: true)
      .where(valid_from: ..date)
      .where("valid_to IS NULL OR valid_to >= ?", date)
  }

  # The tiers that could apply to a booking: global tiers, tiers scoped to
  # its lodge, and — when it has one — tiers scoped to its accommodation
  # type (domain §3.14). A booking with no accommodation type matches only
  # global and lodge-scoped tiers.
  scope :for_scopes, ->(lodge_id:, accommodation_type_id: nil) {
    if accommodation_type_id.present?
      where(
        "(lodge_id IS NULL OR lodge_id = :lodge_id) AND " \
        "(accommodation_type_id IS NULL OR accommodation_type_id = :type_id)",
        lodge_id: lodge_id,
        type_id: accommodation_type_id
      )
    else
      where("(lodge_id IS NULL OR lodge_id = :lodge_id) AND accommodation_type_id IS NULL",
            lodge_id: lodge_id)
    end
  }

  # The tiers whose half-open credit range covers the claimed credits
  # (domain §3.14): `min_credits` inclusive, `max_credits` exclusive.
  scope :covering, ->(credits) {
    where("min_credits <= ?", credits)
      .where("max_credits IS NULL OR max_credits > ?", credits)
  }

  # The specificity ordering from domain §3.14, written out longhand because
  # the expression cannot reference an aliased column:
  #
  #   (CASE WHEN lodge_id IS NOT NULL THEN 1 ELSE 0 END) +
  #   (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
  #   min_credits DESC
  scope :by_specificity, -> {
    order(
      Arel.sql(<<~SQL.squish),
        (CASE WHEN lodge_id IS NOT NULL THEN 1 ELSE 0 END) +
        (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
        min_credits DESC
      SQL
      id: :desc
    )
  }

  # The tier covers credits in [min_credits, max_credits).
  def covers_credits?(credits)
    return false if credits < min_credits
    return true if max_credits.nil?

    credits < max_credits
  end

  private

  # The range is half-open: [min_credits, max_credits). An empty range
  # (max_credits == min_credits) is valid and intentional — the `non_member`
  # tier covers [0, 0), i.e. no claimed credits at all (domain §3.14).
  def credit_range_is_ordered
    return if max_credits.nil? || min_credits.nil?
    return if max_credits >= min_credits

    errors.add(:max_credits, "must be greater than or equal to min_credits")
  end

  def valid_to_not_before_valid_from
    return if valid_to.blank? || valid_from.blank?
    return if valid_to >= valid_from

    errors.add(:valid_to, "must be on or after valid_from")
  end
end
