# Raised when the member discount reference table is inconsistent
# (domain §3.14, decision D2 in
# architecture/06-pricing-services-plan.md).
#
# This does **not** cover a member claiming zero credits: that case
# deliberately resolves to the `non_member` tier at 0%. It covers a missing
# `non_member` seed, or a member with one or more credits who matches no
# tier — both mean the reference data needs fixing.
class DiscountTierNotFound < PricingServiceError
  attr_reader :claimed_credits

  # @param claimed_credits [Integer, nil] the credits that matched no tier
  # @param reason [String, nil]
  def initialize(claimed_credits: nil, reason: nil)
    @claimed_credits = claimed_credits

    super(
      reason ||
        if claimed_credits
          "No member discount tier covers #{claimed_credits} work-party credits."
        else
          "The member discount tiers are missing the non-member tier."
        end
    )
  end
end
