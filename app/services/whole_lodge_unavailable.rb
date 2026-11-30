# Raised when a whole-lodge booking cannot be fulfilled because some of
# the lodge's active beds are not free for the requested nights
# (domain §4.5).
#
# A whole-lodge request resolves to **every** active bed at the lodge, so
# it is bookable only when all of them are free. A bed already held by
# another booking, or closed for maintenance, blocks the whole request.
# Like a bed-kind refusal, this is a domain error the caller can explain —
# not a `RecordNotUnique` naming a database index.
class WholeLodgeUnavailable < BookingServiceError
  attr_reader :lodge, :requested_count, :available_count

  # @param lodge [Lodge] the lodge the booking was requested at
  # @param requested_count [Integer] the number of active beds requested
  # @param available_count [Integer] how many of them are free
  def initialize(lodge:, requested_count:, available_count:)
    @lodge = lodge
    @requested_count = requested_count
    @available_count = available_count

    bed_word = requested_count == 1 ? "bed" : "beds"
    verb = available_count == 1 ? "is" : "are"
    availability =
      if available_count.zero?
        "none of its #{requested_count} #{bed_word} #{verb} free"
      else
        "only #{available_count} of its #{requested_count} #{bed_word} #{verb} free"
      end

    super("#{lodge.name} is not free for those dates: #{availability}.")
  end
end
