module Pricing
  # Resolves each work-party claim on a booking to its discount tier
  # (domain §3.14).
  #
  # A booking carries one claim per group of beds at the same credit code,
  # so a family with mixed work-party days prices each group at its own
  # tier. A member booking with no claims gets the zero-credit member tier,
  # while a guest or non-member booking gets the non-member sentinel. They
  # price the same today but stay separate so a future rule can diverge.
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
    # @param bed_count [Integer, nil] the beds being priced, when the caller
    #   knows them before allocation (a quote). Defaults to `booking.bed_count`.
    def initialize(booking, bed_count: nil)
      @booking = booking
      @bed_count = bed_count
    end

    attr_reader :booking

    # @raise [DiscountTierNotFound] when a claim matches no tier
    # @return [Array<Group>] at least one group
    def call
      # A guest is never in a member tier, whatever was submitted (domain
      # §3.14). The model forbids storing claims for a non-member booking;
      # this guard keeps the pricing engine honest on its own.
      return [ non_member_group ] unless booking.is_member_booking?

      claims = booking.credit_claims.to_a
      return [ member_zero_group ] if claims.empty?

      claims.map do |claim|
        Group.new(credits: claim.credits, tier: tier_for(claim.credits), beds: claim.bed_count)
      end
    end

    private

    # A guest or non-member booking has no member tier. The group covers the
    # beds being priced so the calculator can assert exact coverage.
    def non_member_group
      Group.new(
        credits: 0,
        tier: named_tier(MemberDiscount::NON_MEMBER_CODE),
        beds: coverage_beds
      )
    end

    # A member who submitted no claims is still a member on zero credits.
    def member_zero_group
      Group.new(
        credits: 0,
        tier: named_tier(MemberDiscount::MEMBER_ZERO_CODE),
        beds: coverage_beds
      )
    end

    def coverage_beds
      return 1 if booking.product&.room?

      (@bed_count.nil? ? booking.bed_count : @bed_count).to_i
    end

    def named_tier(code)
      record = MemberDiscount.find_by(code: code)

      if record.nil?
        raise DiscountTierNotFound.new(reason: "The #{code} discount tier is missing.")
      end

      Tier.new(record: record, claimed_credits: 0)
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
