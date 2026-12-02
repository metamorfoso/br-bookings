# Raised when a whole-lodge booking is requested at a lodge with no active
# beds (domain §3.9a, §4.5).
#
# There is nothing to sell and nothing to hold, so this is a configuration
# fault rather than an availability refusal.
class NoActiveBeds < BookingServiceError
  attr_reader :lodge

  # @param lodge [Lodge] the lodge with no active beds
  def initialize(lodge:)
    @lodge = lodge

    super("#{lodge.name} has no active beds to book as a whole lodge.")
  end
end
