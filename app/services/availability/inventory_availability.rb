module Availability
  # Availability for one pool of bookable units at a lodge: either
  # standalone beds or rooms. A unit is free on a night when no assignment
  # holds it and no closure covers it (whole lodge or that unit).
  class InventoryAvailability
    UNIT_KINDS = %i[bed room].freeze

    def initialize(lodge:, start_date:, end_date:, pool:)
      @lodge = lodge
      @start_date = start_date
      @end_date = end_date
      @pool = pool.to_sym
      raise ArgumentError, "unknown pool #{pool.inspect}" unless UNIT_KINDS.include?(@pool)

      @assigned = {}
      @closed = {}
    end

    attr_reader :lodge, :start_date, :end_date, :pool

    def nights
      @nights ||= (start_date...end_date).to_a
    end

    def active
      @active ||= unit_model.where(lodge_id: lodge.id, active: true)
                            .order(:id).to_a
    end

    def free_units
      @free_units ||= active.reject { |unit| busy_nights_for(unit).any? }
    end

    def free?(unit)
      busy_nights_for(unit).empty?
    end

    # The nights on which one unit is unavailable, sorted.
    def busy_nights_for(unit)
      (assigned_nights_for(unit) | closed_nights_for(unit)).sort
    end

    # Bed-pool convenience, kept because callers and tests ask in these terms.
    def active_beds
      active
    end

    def free_beds
      free_units
    end

    def free_counts_by_kind
      @free_counts_by_kind ||= free_units.group_by(&:kind).transform_values(&:size)
    end

    # Room-pool convenience.
    def active_rooms
      active
    end

    def free_rooms
      free_units
    end

    private

    def unit_model
      pool == :bed ? Bed : Room
    end

    def assignment_model
      pool == :bed ? BedAssignment : RoomAssignment
    end

    def assignment_fk
      pool == :bed ? :bed_id : :room_id
    end

    def closure_fk
      pool == :bed ? :bed_id : :room_id
    end

    def assigned_nights_for(unit)
      @assigned[unit.id] ||= assignment_model
        .where(assignment_fk => unit.id)
        .where(night_date: start_date...end_date)
        .pluck(:night_date)
    end

    def closed_nights_for(unit)
      @closed[unit.id] ||= LodgeClosure
        .where(lodge_id: lodge.id)
        .where(
          "(#{closure_fk} = :unit_id) OR (bed_id IS NULL AND room_id IS NULL)",
          unit_id: unit.id
        )
        .where(date: start_date...end_date)
        .pluck(:date)
    end
  end
end
