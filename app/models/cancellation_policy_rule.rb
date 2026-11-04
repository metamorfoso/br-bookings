# Configurable cancellation policy rules (domain §3.15). The most specific
# applicable rule wins; the admin may override per cancellation.
class CancellationPolicyRule < ApplicationRecord
  belongs_to :lodge, optional: true
  belongs_to :accommodation_type, optional: true

  validates :name, presence: true
  validates :days_before_check_in_min, numericality: { greater_than_or_equal_to: 0 }
  validates :refund_percentage, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }
  validates :valid_from, presence: true
  validate :day_range_is_ordered
  validate :valid_to_not_before_valid_from

  scope :active_on, ->(date) {
    where(active: true)
      .where(valid_from: ..date)
      .where("valid_to IS NULL OR valid_to >= ?", date)
  }

  # The specificity ordering from domain §3.15 / §11.11, written out longhand
  # because the expression cannot reference an aliased column:
  #
  #   (CASE WHEN lodge_id IS NOT NULL THEN 2 ELSE 0 END) +
  #   (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
  #   days_before_check_in_min DESC,
  #   priority ASC
  scope :by_specificity, -> {
    order(
      Arel.sql(<<~SQL.squish),
        (CASE WHEN lodge_id IS NOT NULL THEN 2 ELSE 0 END) +
        (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
        days_before_check_in_min DESC,
        priority ASC
      SQL
      id: :asc
    )
  }

  # The rule covers days-until-check-in in
  # [days_before_check_in_min, days_before_check_in_max).
  def covers_days_before_check_in?(days)
    return false if days < days_before_check_in_min
    return true if days_before_check_in_max.nil?

    days < days_before_check_in_max
  end

  private

  def day_range_is_ordered
    return if days_before_check_in_max.nil? || days_before_check_in_min.nil?
    return if days_before_check_in_max > days_before_check_in_min

    errors.add(:days_before_check_in_max, "must be greater than days_before_check_in_min")
  end

  def valid_to_not_before_valid_from
    return if valid_to.blank? || valid_from.blank?
    return if valid_to >= valid_from

    errors.add(:valid_to, "must be on or after valid_from")
  end
end
