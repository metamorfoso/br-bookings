module Pricing
  # Resolves each work-party claim on a booking to its discount tier
  # (domain §3.14).
  #
  # A booking carries one claim per group of beds at the same credit code,
  # so a family with mixed work-party days prices each group at its own
  # tier. A booking with no claims (a guest, or a member who claimed
  # nothing) gets a single zero-percent group covering the whole price, so
  # the calculator never has to special-case "no discount".
  class ClaimsResolver
    # One claim's tier plus how many beds it covers.
    Group = Struct.new(:credits, :tier, :beds, keyword_init: true) do
      def code = tier.code
      def display_name = tier.display_name
      def description = tier.description
      def percentage = tier.percentage
      def rule_id = tier.rule_id
      def rule_was_default = tier.rule_was_default
    end

    # The resolved tier plus the credits the claim declared.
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

    # @raise [DiscountTierNotFound] when a claim matches no tier
    # @return [Array<Group>] at least one group
    def call
      # A guest is never in a member tier, whatever was submitted (domain
      # §3.14). The form already drops a guest's claims; this guard keeps
      # the pricing engine honest on its own.
      return [ no_claim_group ] unless booking.is_member_booking?

      claims = booking.credit_claims.to_a
      return [ no_claim_group ] if claims.empty?

      claims.map do |claim|
        Group.new(credits: claim.credits, tier: tier_for(claim.credits), beds: claim.bed_count)
      end
    end

    private

    # The 0% row is mandatory reference data: it is what both a guest and a
    # zero-credit member receive (domain §3.14, decision D2). One bed is
    # enough because the calculator weights groups by their share.
    def no_claim_group
      record = MemberDiscount.find_by(code: "non_member")

      if record.nil?
        raise DiscountTierNotFound.new(reason: "The non-member discount tier is missing.")
      end

      Group.new(credits: 0, tier: Tier.new(record: record, claimed_credits: 0), beds: 1)
    end

    def tier_for(credits)
      tier = MemberDiscount
             .active_on(booking.start_date)
             .for_scopes(
               lodge_id: booking.lodge_id,
               accommodation_type_id: booking.accommodation_type_id
             )
             .covering(credits)
             .by_specificity
             .first

      if tier.nil?
        raise DiscountTierNotFound.new(claimed_credits: credits)
      end

      Tier.new(record: tier, claimed_credits: credits)
    end
  end
end
