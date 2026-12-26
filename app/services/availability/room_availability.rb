module Availability
  # Availability of a lodge's bookable rooms over a date range.
  class RoomAvailability < InventoryAvailability
    def initialize(lodge:, start_date:, end_date:)
      super(lodge: lodge, start_date: start_date, end_date: end_date, pool: :room)
    end
  end
end
