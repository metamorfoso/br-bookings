# A bookable property belonging to the club (domain §3.1).
class Lodge < ApplicationRecord
  has_many :beds, dependent: :destroy
  has_many :rooms, dependent: :destroy
  has_many :lodge_closures, dependent: :destroy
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

  def policy
    policies.find_by(target_kind: "lodge", target_id: id)
  end

  # The policy in force for a given night. A policy is dated: it applies
  # from `valid_from` until `valid_to` (exclusive of nil), and only while
  # it is active (domain §3.6a).
  #
  # `policy` above returns the row without regard to dates, because a
  # target has at most one policy row. Which of its switches apply to a
  # particular booking is a date question, so it is answered here.
  def effective_policy(on_date)
    policies
      .where(target_kind: "lodge", target_id: id)
      .where(active: true)
      .where(valid_from: ..on_date)
      .where("valid_to IS NULL OR valid_to >= ?", on_date)
      .first
  end

  validates :name, presence: true
  validates :name, uniqueness: { case_sensitive: false }

  # The lodge's flat pool of beds (domain §3.5).
  def beds_total
    beds.count
  end

  def people_capacity
    beds.sum(:capacity)
  end

  # The beds the lodge currently offers, as opposed to the ones it has
  # ever had. A whole-lodge booking resolves to these and to no others
  # (domain §4.5), and the lodge rollup compares beds *assigned* against
  # beds *active at the time of inquiry* (domain §4.6).
  def active_beds
    beds.active
  end

  def rooms_total
    rooms.count
  end

  def active_rooms
    rooms.active
  end
end
