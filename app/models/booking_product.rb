# Describes one product a booking can select (domain §3.9, §11.19).
#
# A single table of facts keeps product-specific switches out of the
# services that create, resolve, price and submit bookings.
class BookingProduct
  Product = Struct.new(
    :kind,
    :price_basis,
    :policy_switch,
    :requires_room,
    :needs_approval,
    :request_shape,
    :occupies_beds,
    :occupies_rooms,
    :line_item_kind,
    :multiplies_beds,
    keyword_init: true
  ) do
    def whole_lodge?
      kind == "lodge"
    end

    def room?
      kind == "room"
    end

    def bed?
      kind == "bed"
    end
  end

  PRODUCTS = {
    "bed" => Product.new(
      kind: "bed", price_basis: "bed", policy_switch: :allows_bed_target?,
      requires_room: false, needs_approval: false, request_shape: :bed_mix,
      occupies_beds: true, occupies_rooms: false, line_item_kind: "bed_charge",
      multiplies_beds: true
    ),
    "room" => Product.new(
      kind: "room", price_basis: "room", policy_switch: :allows_room_target?,
      requires_room: true, needs_approval: false, request_shape: :single_room,
      occupies_beds: false, occupies_rooms: true, line_item_kind: "room_charge",
      multiplies_beds: false
    ),
    "lodge" => Product.new(
      kind: "lodge", price_basis: "lodge", policy_switch: :allows_whole_target?,
      requires_room: false, needs_approval: true, request_shape: :whole_inventory,
      occupies_beds: true, occupies_rooms: true, line_item_kind: "lodge_charge",
      multiplies_beds: false
    )
  }.freeze

  def self.for(kind)
    PRODUCTS[kind.to_s]
  end
end
