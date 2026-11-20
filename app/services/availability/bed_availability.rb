module Availability
  # The availability of a lodge's beds over a date range.
  #
  # This is the one place that decides what "free" means, so the booking
  # form, the allocator and any future reporting all agree (domain §4.5).
  #
  # A bed is free on a night when:
  #
  # 1. no `BedAssignment` row holds it on that night (domain §3.10), and
  # 2. no `LodgeClosure` covers it on that night — either the whole lodge
  #    or that specific bed (domain §3.6).
  #
  # Availability is *derived*, never stored. The `BedAssignment` rows are
  # the authority on occupancy; closures are the exceptions on top.
  #
  # The object is constructed for a lodge and a date range and then queried.
  # It reads the database once per query, so a caller that needs several
  # answers should build it once and ask several questions.
  class BedAvailability
    # @param lodge [Lodge] the lodge whose beds are being considered
    # @param start_date [Date] the first night of the range (inclusive)
    # @param end_date [Date] the night after the last one (exclusive)
    def initialize(lodge:, start_date:, end_date:)
      @lodge = lodge
      @start_date = start_date
      @end_date = end_date
    end

    attr_reader :lodge, :start_date, :end_date

    # The nights in the range. Mirrors `Booking#night_dates`: `end_date`
    # is the checkout day, so it is not occupied.
    #
    # @return [Array<Date>]
    def nights
      @nights ||= (start_date...end_date).to_a
    end

    # The beds the lodge currently offers (domain §3.5).
    #
    # @return [ActiveRecord::Relation<Bed>]
    def active_beds
      @active_beds ||= lodge.beds.active.order(:capacity, :id)
    end

    # The beds that are occupied on at least one night in the range.
    #
    # @return [Array<Bed>]
    def busy_beds
      @busy_beds ||= active_beds.to_a.select { |bed| busy_nights_for(bed).any? }
    end

    # The beds that are free on *every* night in the range.
    #
    # This is the set the allocator draws from: a bed that is free on
    # Monday but taken on Thursday cannot hold the whole stay.
    #
    # @return [Array<Bed>]
    def free_beds
      @free_beds ||= active_beds.to_a.reject { |bed| busy_nights_for(bed).any? }
    end

    # How many beds of each kind are free for the whole range.
    #
    # @return [Hash{String => Integer}]
    def free_counts_by_kind
      @free_counts_by_kind ||= free_beds.group_by(&:kind).transform_values(&:size)
    end

    # The nights on which a given bed is unavailable.
    #
    # @param bed [Bed]
    # @return [Array<Date>]
    def busy_nights_for(bed)
      @busy_nights ||= {}
      @busy_nights[bed.id] ||= busy_nights_for_uncached(bed)
    end

    # Whether a bed is free on every night in the range.
    #
    # @param bed [Bed]
    # @return [Boolean]
    def free?(bed)
      busy_nights_for(bed).empty?
    end

    private

    def busy_nights_for_uncached(bed)
      assigned = assigned_nights_for(bed)
      closed = closed_nights_for(bed)

      (assigned | closed).sort
    end

    # The nights this bed is held by a booking.
    def assigned_nights_for(bed)
      BedAssignment
        .where(bed_id: bed.id)
        .where(night_date: start_date...end_date)
        .pluck(:night_date)
    end

    # The nights this bed is closed. A closure with a nil `bed_id` closes
    # the whole lodge, so it closes every bed in it (domain §3.6).
    def closed_nights_for(bed)
      LodgeClosure
        .where(lodge_id: lodge.id)
        .where(bed_id: [ nil, bed.id ])
        .where(date: start_date...end_date)
        .pluck(:date)
    end
  end
end
