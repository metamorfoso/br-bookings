module Admin
  # The read-only bed calendar for one lodge and one month
  # (architecture/13 section 4.12). Free counts are per kind so the admin
  # can see what a closure or a booking actually removed.
  class AvailabilityGrid
    Day = Struct.new(
      :date, :total_by_kind, :free_by_kind, :held, :closed, :conflict, :whole_lodge_closed,
      keyword_init: true
    ) do
      def free_total
        free_by_kind.values.sum
      end

      def total
        total_by_kind.values.sum
      end

      def closed?
        whole_lodge_closed
      end
    end

    attr_reader :lodge, :month

    def initialize(lodge:, month: Date.current)
      @lodge = lodge
      @month = month.beginning_of_month
    end

    def days
      @days ||= (month..month.end_of_month).to_a.map { |date| build_day(date) }
    end

    def active_beds
      @active_beds ||= lodge.beds.active.order(:kind, :capacity, :id).to_a
    end

    def bed_kinds
      @bed_kinds ||= active_beds.group_by(&:kind).transform_values(&:size).sort.to_h
    end

    def total_by_kind
      @total_by_kind ||= active_beds.group_by(&:kind).transform_values(&:size)
    end

    private

    def build_day(date)
      assigned = assigned_beds_by_date[date]
      closed = closed_beds_by_date[date]
      whole_lodge_closed = whole_lodge_closed_dates.include?(date)

      unavailable = (assigned | closed)
      free_beds = active_beds.reject { |bed| unavailable.include?(bed.id) }
      free_by_kind = total_by_kind.keys.index_with do |kind|
        free_beds.count { |bed| bed.kind == kind }
      end

      Day.new(
        date: date,
        total_by_kind: total_by_kind,
        free_by_kind: free_by_kind,
        held: (assigned & active_bed_ids).size,
        closed: (closed & active_bed_ids).size,
        conflict: (assigned & closed).any?,
        whole_lodge_closed: whole_lodge_closed
      )
    end

    def date_range
      month..month.end_of_month
    end

    def active_bed_ids
      @active_bed_ids ||= active_beds.map(&:id)
    end

    def assigned_beds_by_date
      @assigned_beds_by_date ||= BedAssignment
        .where(bed_id: active_bed_ids, night_date: date_range)
        .pluck(:night_date, :bed_id)
        .each_with_object(Hash.new { |hash, key| hash[key] = Set.new }) do |(date, bed_id), result|
          result[date] << bed_id
        end
    end

    def closures
      @closures ||= LodgeClosure.where(lodge_id: lodge.id, date: date_range)
                                .pluck(:date, :bed_id, :room_id)
    end

    def closed_beds_by_date
      @closed_beds_by_date ||= begin
        result = Hash.new { |hash, key| hash[key] = Set.new }
        whole_lodge_dates = Set.new

        closures.each do |date, bed_id, room_id|
          if bed_id.nil? && room_id.nil?
            whole_lodge_dates << date
            result[date].merge(active_bed_ids)
          elsif bed_id.present?
            result[date] << bed_id
          end
        end

        @whole_lodge_closed_dates = whole_lodge_dates
        result
      end
    end

    def whole_lodge_closed_dates
      closed_beds_by_date
      @whole_lodge_closed_dates
    end
  end
end
