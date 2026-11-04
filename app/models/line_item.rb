# Itemised bill line (domain §3.12).
#
# The sum of `amount` should equal Booking.total, with `discount` lines
# contributing negatively.
class LineItem < ApplicationRecord
  enum :kind, {
    bed_charge: 0,
    room_charge: 1,
    lodge_charge: 2,
    discount: 3,
    fee: 4,
    extra: 5,
    refund: 6
  }, prefix: true

  belongs_to :booking

  validates :description, presence: true
  validates :quantity, numericality: { greater_than: 0 }
  validates :amount, numericality: true

  scope :ordered, -> { order(:display_order, :id) }
end
