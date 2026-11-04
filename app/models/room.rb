# A bookable space within a lodge (domain §3.4). Has beds.
class Room < ApplicationRecord
  belongs_to :lodge
  belongs_to :accommodation_type
  has_many :beds, dependent: :destroy
  has_many :room_closures, dependent: :destroy
  has_many :pricing_tables, -> { where(scope_kind: "room") },
           class_name: "PricingTable", foreign_key: :scope_id, inverse_of: false
  has_many :pricing_overrides, -> { where(scope_kind: "room") },
           class_name: "PricingOverride", foreign_key: :scope_id, inverse_of: false
  has_many :bookings, dependent: :nullify
  has_many :policies, -> { where(target_kind: "room") },
           class_name: "Policy", foreign_key: :target_id, inverse_of: false,
           dependent: :destroy

  validates :name, presence: true

  # Capacity is derived, never stored (domain §3.4). There are two different
  # numbers and conflating them is a bug waiting to happen:
  #
  #   beds_total      — count of beds; how many *bookable units*
  #   people_capacity — sum of bed capacities; how many *people*
  #
  # "The room is fully booked" is a statement about beds_total (every bed
  # occupied), not about people_capacity.
  def beds_total
    beds.count
  end

  def people_capacity
    beds.sum(:capacity)
  end

  # A room may be offered either whole or per bed, or both (domain §3.6a).
  def policy
    policies.find_by(target_kind: "room", target_id: id)
  end
end
