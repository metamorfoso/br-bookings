module Pricing
  # Selects the `MemberDiscount` tier that applies to a booking (domain
  # §3.14).
  #
  # Two paths, deliberately distinct:
  #
  # * a **guest** ignores `member_work_party_credits` entirely and receives
  #   the seeded `non_member` tier at 0%;
  # * a **member** resolves by credits, with the specificity tie-break from
  #   §3.14. A member claiming zero (or nil) credits also receives
  #   `non_member` at 0% — no lookup is attempted, because `RM30` starts at
  #   one credit (decision D2).
  class DiscountResolver
    # The selected tier plus the credits the booking claimed.
    Tier = Struct.new(:record, :claimed_credits, keyword_init: true) do
      def code = record.code
      def display_name = record.display_name
      def description = record.description
      def percentage = record.percentage
      def rule_id = record.id
      def rule_was_default = record.is_default
    end

    # @param booking [Booking]
    def initialize(booking)
      @booking = booking
    end

    attr_reader :booking

    # @raise [DiscountTierNotFound] when the reference tier table is inconsistent
    # @return [Tier]
    def call
      return non_member_tier if !booking.is_member_booking? || claimed_credits.zero?

      tier = matching_tier

      if tier.nil?
        raise DiscountTierNotFound.new(claimed_credits: claimed_credits)
      end

      Tier.new(record: tier, claimed_credits: claimed_credits)
    end

    private

    def claimed_credits
      booking.member_work_party_credits.to_i
    end

    # The 0% row is mandatory reference data: it is what both a guest and a
    # zero-credit member receive (domain §3.14, decision D2).
    def non_member_tier
      record = MemberDiscount.find_by(code: "non_member")

      if record.nil?
        raise DiscountTierNotFound.new(reason: "The non-member discount tier is missing.")
      end

      Tier.new(record: record, claimed_credits: 0)
    end

    def matching_tier
      MemberDiscount
        .active_on(booking.start_date)
        .for_scopes(
          lodge_id: booking.lodge_id,
          accommodation_type_id: booking.accommodation_type_id
        )
        .covering(claimed_credits)
        .by_specificity
        .first
    end
  end
end
