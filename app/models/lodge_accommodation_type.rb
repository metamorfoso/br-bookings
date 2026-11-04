# Join model: which accommodation types each lodge offers (domain §3.3).
class LodgeAccommodationType < ApplicationRecord
  belongs_to :lodge
  belongs_to :accommodation_type

  validates :lodge_id, uniqueness: { scope: :accommodation_type_id }
end
