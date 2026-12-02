# Raised when a booking names an accommodation type the lodge does not sell
# (domain §3.3, §3.9).
#
# Pricing resolves against the accommodation-type scope, so accepting an
# unlinked type would price the stay against the wrong scope without an
# error. The pair is checked before the row is written.
class AccommodationTypeNotOffered < BookingServiceError
  attr_reader :lodge, :accommodation_type

  # @param lodge [Lodge] the lodge the booking was requested at
  # @param accommodation_type [AccommodationType] the type that is not offered
  def initialize(lodge:, accommodation_type:)
    @lodge = lodge
    @accommodation_type = accommodation_type

    super("#{lodge.name} does not offer the #{accommodation_type.code.inspect} accommodation type.")
  end
end
