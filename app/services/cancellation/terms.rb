module Cancellation
  # The cancellation windows a guest can act on for a stay, expressed as
  # concrete dates (domain §3.15 "Booker-facing transparency").
  #
  # A rule is resolved for each segment of days-until-check-in, so the
  # result follows the same specificity rules as an actual cancellation.
  # The service reads only; `BookingCanceller` still recomputes under the
  # lock when a cancellation is submitted.
  class Terms
    Entry = Struct.new(:refund_percentage, :first_cancel_date, :last_cancel_date,
                       keyword_init: true)

    attr_reader :lodge, :accommodation_type, :start_date, :as_of

    def initialize(lodge:, start_date:, accommodation_type: nil, as_of: Time.zone.today)
      @lodge = lodge
      @accommodation_type = accommodation_type
      @start_date = start_date&.to_date
      @as_of = as_of.to_date
    end

    # @return [Array<Entry>] chronological, earliest cancellation date first
    def call
      return [] if start_date.nil?

      days_until_check_in = (start_date - as_of).to_i
      return [] if days_until_check_in.negative?

      entries = boundaries(days_until_check_in).each_cons(2).filter_map do |low, high|
        next if high <= low

        rule = rule_on(start_date - low)
        Entry.new(
          refund_percentage: rule&.refund_percentage,
          first_cancel_date: start_date - (high - 1),
          last_cancel_date: start_date - low
        )
      end

      merge_adjacent(entries).reverse
    end

    private

    def boundaries(days_until_check_in)
      top = days_until_check_in + 1
      ([ 0, top ] + rules.flat_map do |rule|
        [ rule.days_before_check_in_min, rule.days_before_check_in_max ]
      end.compact).select { |day| day.between?(0, top) }.uniq.sort
    end

    def rule_on(cancellation_date)
      PolicyResolver.new(booking, on: cancellation_date).call
    end

    def booking
      @booking ||= Booking.new(
        lodge: lodge,
        accommodation_type: accommodation_type,
        start_date: start_date,
        end_date: start_date + 1
      )
    end

    def rules
      @rules ||= CancellationPolicyRule
                 .active_on(as_of)
                 .where(lodge_id: [ nil, lodge.id ])
                 .where(accommodation_type_id: accommodation_type_filter)
                 .to_a
    end

    def accommodation_type_filter
      accommodation_type.present? ? [ nil, accommodation_type.id ] : nil
    end

    def merge_adjacent(entries)
      entries.each_with_object([]) do |entry, merged|
        if merged.any? && merged.last.refund_percentage == entry.refund_percentage
          merged.last.first_cancel_date = entry.first_cancel_date
        else
          merged << entry
        end
      end
    end
  end
end
