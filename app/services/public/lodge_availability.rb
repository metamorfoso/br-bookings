module Public
  # The read-only availability page model for a lodge and date range
  # (architecture/09-public-booking-flow-plan.md §7.3).
  #
  # It owns date-range parsing and validation and delegates every "is it
  # free?" question to `Availability::BedAvailability`, the single source of
  # truth. It merges the free counts with the lodge's active bed counts only
  # to show kinds that currently have zero free beds.
  class LodgeAvailability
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

    # A blank range is not an error; it is the page asking for dates.
    def dates_chosen?
      start_date.present? && end_date.present?
    end

    # True when the range is present and well formed, which is the only
    # state in which availability or a quote can be derived.
    def ready?
      dates_chosen? && valid?
    end

    def nights
      return [] unless ready?

      (start_date...end_date).to_a
    end

    def policy
      return nil unless ready?

      @policy ||= lodge.effective_policy(start_date)
    end

    def bed_offered?
      !!offer_policy&.allows_bed_target?
    end

    def room_offered?
      !!offer_policy&.allows_room_target?
    end

    def whole_lodge_offered?
      !!offer_policy&.allows_whole_target?
    end

    # Before a date range is chosen there is no dated policy to ask, so the
    # lodge's policy for today decides whether to show the bed controls.
    # That keeps the bed selector on screen from the first render instead of
    # popping in when the dates arrive.
    def offer_policy
      return policy if ready?

      @offer_policy ||= lodge.effective_policy(today)
    end

    def any_offer?
      bed_offered? || room_offered? || whole_lodge_offered?
    end

    # A date range that can actually show the booking form.
    def bookable?
      ready? && any_offer? && (free_beds.any? || free_rooms.any? || whole_lodge_available?)
    end

    # Free beds by kind, including kinds with zero free beds. Before the
    # dates are chosen the free count is unknown (`nil`) but the kinds and
    # totals are already known from the lodge, so the selector can render.
    #
    # @return [Array<Hash>] `[{ kind:, total:, free: }, ...]`
    def kinds
      @kinds ||= active_counts_by_kind.map do |kind, total|
        {
          kind: kind,
          total: total,
          free: ready? ? free_counts_by_kind.fetch(kind, 0) : nil
        }
      end
    end

    def free_beds
      return [] unless ready?

      availability.free_beds
    end

    def active_beds
      return [] unless ready?

      @active_beds ||= availability.active_beds.to_a
    end

    def free_counts_by_kind
      return {} unless ready?

      availability.free_counts_by_kind
    end

    # Active rooms with their free flag for the range (nil before dates).
    def rooms
      @rooms ||= lodge.active_rooms.order(:name).map do |room|
        { room: room, free: ready? ? room_availability.free?(room) : nil }
      end
    end

    def free_rooms
      return [] unless ready?

      @free_rooms ||= rooms.filter_map { |row| row[:room] if row[:free] }
    end

    def active_rooms
      return [] unless ready?

      @active_rooms ||= rooms.map { |row| row[:room] }
    end

    def whole_lodge_available?
      return false unless ready?

      beds_complete = active_beds.empty? || free_beds.size == active_beds.size
      rooms_complete = active_rooms.empty? || free_rooms.size == active_rooms.size
      (active_beds.any? || active_rooms.any?) && beds_complete && rooms_complete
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
        @start_date = nil
        @end_date = nil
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

    def room_availability
      @room_availability ||= Availability::RoomAvailability.new(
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
