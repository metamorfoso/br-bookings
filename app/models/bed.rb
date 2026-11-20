# A bookable sleeping unit within a lodge (domain §3.5). This is the atomic
# unit of inventory: availability is tracked per bed per night.
class Bed < ApplicationRecord
  # The kind of sleeping unit. Deliberately a string column with an inclusion
  # validation rather than a lookup table or a Rails enum (domain §3.5).
  KINDS = %w[bunk single double queen king sofa triple other].freeze

  # Suggested people-capacity when an admin picks a kind. A UI convenience
  # only — Bed.capacity is authoritative and overridable.
  DEFAULT_CAPACITY = {
    "bunk" => 1, "single" => 1, "double" => 2, "queen" => 2,
    "king" => 2, "sofa" => 2, "triple" => 3, "other" => 1
  }.freeze

  belongs_to :lodge
  has_many :bed_assignments, dependent: :destroy
  has_many :lodge_closures, dependent: :destroy

  validates :kind, inclusion: { in: KINDS }
  validates :capacity, numericality: { greater_than: 0 }
  validates :capacity, numericality: { only_integer: true }

  # The beds the lodge currently offers. A bed deactivated after a booking
  # was made still counts as assigned to that booking (domain §3.10), so
  # deactivation removes a bed from the *offer* but not from the record.
  scope :active, -> { where(active: true) }
end
