module Public
  # The read-only availability page model for a lodge and date range
  # (architecture/09-public-booking-flow-plan.md §7.3).
  #
  # It owns date-range parsing and validation and delegates every "is it
  # free?" question to `Availability::BedAvailability`, the single source of
  # truth. It merges the free counts with the lodge's active bed counts only
  # to show kinds that currently have zero free beds.
  class LodgeAvailability
    DEFAULT_STAY = 1 # night: today -> tomorrow

    attr_reader :lodge, :errors, :start_date, :end_date

    # @param lodge [Lodge]
    # @param start_date [String, Date, nil] ISO-8601 check-in
    # @param end_date [String, Date, nil] ISO-8601 checkout (exclusive)
    # @param today [Date] the day "past" is measured against
    def initialize(lodge:, start_date: nil, end_date: nil, today: Time.zone.today)
      @lodge = lodge
      @today = today
      @errors = []
      parse_dates(start_date, end_date)
    end

    def today = @today

    def valid?
      errors.empty?
    end

    def nights
      return [] unless valid?

      (start_date...end_date).to_a
    end

    def policy
      return nil unless valid?

      @policy ||= lodge.effective_policy(start_date)
    end

    def bed_offered?
      !!policy&.allows_bed_target?
    end

    def whole_lodge_offered?
      !!policy&.allows_whole_target?
    end

    def any_offer?
      bed_offered? || whole_lodge_offered?
    end

    # Free beds by kind, including kinds with zero free beds.
    #
    # @return [Array<Hash>] `[{ kind:, total:, free: }, ...]`
    def kinds
      return [] unless valid?

      @kinds ||= active_counts_by_kind.map do |kind, total|
        { kind: kind, total: total, free: free_counts_by_kind.fetch(kind, 0) }
      end
    end

    def free_beds
      return [] unless valid?

      availability.free_beds
    end

    def active_beds
      return [] unless valid?

      @active_beds ||= availability.active_beds.to_a
    end

    def free_counts_by_kind
      return {} unless valid?

      availability.free_counts_by_kind
    end

    def whole_lodge_available?
      return false unless valid?

      active_beds.any? && free_beds.size == active_beds.size
    end

    # The kind to preselect on first load: the smallest-capacity free kind,
    # where "kind" means the bed's own kind and the smallest bed of it
    # (architecture/09-public-booking-flow-plan.md §3, "Default selection").
    def default_bed_kind
      free_beds.min_by { |bed| [ bed.capacity, bed.id ] }&.kind
    end

    private

    def parse_dates(start_date, end_date)
      if blank?(start_date) && blank?(end_date)
        @start_date = @today
        @end_date = @today + DEFAULT_STAY
        return
      end

      @start_date = parse_date(start_date)
      @end_date = parse_date(end_date)

      if @start_date.nil? || @end_date.nil?
        errors << "Choose valid check-in and check-out dates."
        return
      end

      errors << "Check-in cannot be in the past." if @start_date < @today
      errors << "Check-out must be after check-in." unless @end_date > @start_date
      if @end_date > @start_date && (@end_date - @start_date).to_i > 60
        errors << "Choose a stay of 60 nights or fewer."
      end
    end

    def parse_date(value)
      return value if value.is_a?(Date)

      Date.iso8601(value.to_s)
    rescue Date::Error, TypeError
      nil
    end

    def blank?(value)
      value.nil? || value.to_s.strip.empty?
    end

    def availability
      @availability ||= Availability::BedAvailability.new(
        lodge: lodge,
        start_date: start_date,
        end_date: end_date
      )
    end

    def active_counts_by_kind
      @active_counts_by_kind ||= lodge.beds.active.group(:kind).count.sort.to_h
    end
  end
end
