module Availability
  # Availability of a lodge's standalone beds over a date range.
  class BedAvailability < InventoryAvailability
    def initialize(lodge:, start_date:, end_date:)
      super(lodge: lodge, start_date: start_date, end_date: end_date, pool: :bed)
    end
  end
end
