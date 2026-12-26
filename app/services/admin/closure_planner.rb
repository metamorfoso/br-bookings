module Admin
  # Read-only plan for a closure batch. The preview and the writer share
  # this object so they cannot disagree about which beds a block closes
  # (architecture/13 section 14.2).
  class ClosurePlanner
    SCOPES = %w[whole_lodge beds room].freeze
    REASONS = LodgeClosure.reasons.keys.freeze

    Plan = Struct.new(
      :lodge, :scope, :bed_kind, :count, :first_night, :last_night, :nights,
      :beds, :room, :free_by_kind, :capacity, :conflicts, :error,
      keyword_init: true
    ) do
      def valid?
        error.nil?
      end

      def whole_lodge?
        scope == "whole_lodge"
      end

      def room_scope?
        scope == "room"
      end
    end

    def initialize(lodge:, scope:, first_night:, last_night:, bed_kind: nil, count: nil, room_id: nil)
      @lodge = lodge
      @scope = scope.to_s
      @first_night = first_night
      @last_night = last_night
      @bed_kind = bed_kind.to_s
      @count = count
      @room_id = room_id
    end

    def call
      dates = parse_dates
      return error_plan(dates[:error]) if dates[:error]

      first = dates[:first]
      last = dates[:last]
      @first_date = first
      @last_date = last
      nights = (first..last).to_a
      base = {
        lodge: lodge, scope: scope, bed_kind: bed_kind, count: count,
        first_night: first, last_night: last, nights: nights,
        beds: [], room: nil, free_by_kind: {}, capacity: 0, conflicts: []
      }

      return error_plan("Choose a scope.", base) unless SCOPES.include?(scope)
      return error_plan("The first night cannot be in the past.", base) if first < Time.zone.today

      case scope
      when "whole_lodge" then whole_lodge_plan(base)
      when "room" then room_plan(base)
      else beds_plan(base)
      end
    end

    private

    attr_reader :lodge, :scope, :first_night, :last_night, :bed_kind, :count, :room_id

    def whole_lodge?
      scope == "whole_lodge"
    end

    def whole_lodge_plan(base)
      conflicts = conflicting_bookings(@first_date, @last_date)

      if conflicts.any?
        return error_plan(
          "#{conflicts.size} booking#{'s' unless conflicts.size == 1} hold inventory on those nights. " \
          "Cancel them first, or pick other dates.",
          base.merge(conflicts: conflicts)
        )
      end

      Plan.new(**base.merge(capacity: lodge.people_capacity, free_by_kind: free_counts))
    end

    def room_plan(base)
      room = lodge.rooms.find_by(id: room_id)
      return error_plan("Choose a room.", base) if room_id.blank?
      return error_plan("Choose a room at this lodge.", base) if room.nil?

      conflicts = conflicting_room_bookings(room, @first_date, @last_date)
      if conflicts.any?
        return error_plan(
          "#{conflicts.size} booking#{'s' unless conflicts.size == 1} hold that room on those nights. " \
          "Cancel them first, or pick other dates.",
          base.merge(conflicts: conflicts, room: room)
        )
      end

      Plan.new(**base.merge(room: room))
    end

    def beds_plan(base)
      return error_plan("Choose a bed kind.", base) unless Bed::KINDS.include?(bed_kind)

      requested = parse_count
      return error_plan("Enter how many beds to block.", base) if requested.nil?
      return error_plan("Block at least one bed.", base) if requested < 1

      free = availability.free_beds.select { |bed| bed.kind == bed_kind }

      if free.size < requested
        return error_plan(
          "Only #{free.size} #{bed_kind} bed#{'s' unless free.size == 1} " \
          "free for every night in that range. Reduce the count or the range.",
          base.merge(free_by_kind: free_counts, count: requested)
        )
      end

      chosen = free.sort_by { |bed| [ bed.capacity, bed.label.to_s, bed.id ] }.first(requested)

      Plan.new(**base.merge(
        count: requested,
        beds: chosen,
        free_by_kind: free_counts,
        capacity: chosen.sum(&:capacity)
      ))
    end

    def availability
      @availability ||= Availability::BedAvailability.new(
        lodge: lodge,
        start_date: @first_date,
        end_date: @last_date + 1
      )
    end

    def free_counts
      availability.free_counts_by_kind
    end

    def conflicting_bookings(first, last)
      bed_ids = BedAssignment.joins(:bed)
                              .where(beds: { lodge_id: lodge.id }, night_date: first..last)
                              .distinct
                              .pluck(:booking_id)
      room_ids = RoomAssignment.joins(:room)
                               .where(rooms: { lodge_id: lodge.id }, night_date: first..last)
                               .distinct
                               .pluck(:booking_id)
      ids = (bed_ids + room_ids).uniq
      return [] if ids.empty?

      Booking.where(id: ids).includes(:lodge).order(:reference).to_a
    end

    def conflicting_room_bookings(room, first, last)
      ids = RoomAssignment.where(room_id: room.id, night_date: first..last)
                          .distinct
                          .pluck(:booking_id)
      return [] if ids.empty?

      Booking.where(id: ids).includes(:lodge).order(:reference).to_a
    end

    def parse_dates
      first = parse_date(first_night)
      last = parse_date(last_night)

      if first.nil? || last.nil?
        return { error: "Choose a first night and a last night." }
      end

      if last < first
        return { error: "The last night must be on or after the first night." }
      end

      { first: first, last: last }
    end

    def parse_date(value)
      return value.to_date if value.is_a?(Date)

      Date.iso8601(value.to_s)
    rescue Date::Error, TypeError
      nil
    end

    def parse_count
      Integer(count)
    rescue ArgumentError, TypeError
      nil
    end

    def error_plan(message, base = {})
      Plan.new(**{
        lodge: lodge, scope: scope, bed_kind: bed_kind, count: count,
        first_night: nil, last_night: nil, nights: [], beds: [], room: nil,
        free_by_kind: {}, capacity: 0, conflicts: []
      }.merge(base).merge(error: message))
    end
  end
end
