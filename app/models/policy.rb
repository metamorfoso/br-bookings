# Admin-controlled rules about *what may be booked* and *at what price*
# (domain §3.6a). Hangs off a Lodge.
#
# The target is a `target_kind` / `target_id` pair rather than a Rails
# polymorphic association (stack §4.2): the set of kinds is fixed and a
# `case` in the resolver is clearer than a dynamically-resolved association.
class Policy < ApplicationRecord
  TARGET_KINDS = %w[lodge].freeze

  belongs_to :pricing_table, optional: true

  validates :target_kind, inclusion: { in: TARGET_KINDS }
  validates :target_id, presence: true
  validates :target_id, uniqueness: { scope: :target_kind }
  validates :valid_from, presence: true

  def allows?(product)
    public_send(product.policy_switch)
  end
  validate :valid_to_not_before_valid_from

  scope :for_target, ->(kind, id) { where(target_kind: kind, target_id: id) }

  def target
    case target_kind
    when "lodge" then Lodge.find_by(id: target_id)
    end
  end

  private

  def valid_to_not_before_valid_from
    return if valid_to.blank? || valid_from.blank?
    return if valid_to >= valid_from

    errors.add(:valid_to, "must be on or after valid_from")
  end
end
