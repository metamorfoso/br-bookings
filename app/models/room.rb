# A named, individually bookable room belonging to a lodge (domain §3.4).
# Its internal beds are not modelled: the room is the bookable unit.
class Room < ApplicationRecord
  belongs_to :lodge
  has_many :room_assignments, dependent: :destroy
  has_many :lodge_closures, dependent: :destroy

  validates :name, presence: true, uniqueness: { scope: :lodge_id, case_sensitive: false }

  scope :active, -> { where(active: true) }
end
