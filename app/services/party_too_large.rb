# Raised when the party is larger than the beds it resolves to can hold
# (domain §4.6).
#
# The check applies to the *mix the member chose*, so it validates their
# own selection rather than a choice the system made for them. A member
# who asks for one bunk and brings two people is refused — correctly,
# because they asked for a bunk (domain §11.16).
class PartyTooLarge < BookingServiceError
  attr_reader :party_size, :capacity

  # @param party_size [Integer] how many people the booking is for
  # @param capacity [Integer] the total capacity of the allocated beds
  def initialize(party_size:, capacity:)
    @party_size = party_size
    @capacity = capacity

    super(
      "A party of #{party_size} does not fit the requested beds, " \
      "which hold #{capacity} #{capacity == 1 ? 'person' : 'people'}."
    )
  end
end
