# Raised when a requested bed kind cannot be fulfilled (domain §4.6).
#
# The refusal is explicit: the system does not substitute a bed of another
# kind and does not quietly reduce the count. A member who asked for a
# double and is told "no double is free for those dates" can act on that;
# a member handed a bunk cannot.
class BedRequestUnfulfillable < BookingServiceError
  attr_reader :bed_kind, :requested_count, :available_count

  # @param bed_kind [String] the kind that could not be fulfilled
  # @param requested_count [Integer] how many beds of that kind were asked for
  # @param available_count [Integer] how many were actually free
  def initialize(bed_kind:, requested_count:, available_count:)
    @bed_kind = bed_kind
    @requested_count = requested_count
    @available_count = available_count

    super(
      if available_count.zero?
        "No #{bed_kind} is free for those dates, but #{requested_count} #{bed_kind} #{requested_count == 1 ? 'was' : 'were'} requested."
      else
        "Only #{available_count} #{bed_kind} #{available_count == 1 ? 'is' : 'are'} free for those dates, but #{requested_count} #{bed_kind} #{requested_count == 1 ? 'was' : 'were'} requested."
      end
    )
  end
end
