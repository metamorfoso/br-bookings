module Snapshots
  # Returned by `Snapshots::Guard` when a stored snapshot cannot be read.
  #
  # It answers the readers the app calls so a malformed record degrades one
  # area instead of raising from every caller. Empty values here are not real
  # data, so check `unreadable?` before rendering them as if they were.
  class Unreadable
    attr_reader :label, :error

    def initialize(label:, error:)
      @label = label
      @error = error
    end

    def unreadable? = true
    def readable? = false

    def to_h = {}
    def raw = {}

    # DiscountSnapshot interface (domain §6.1)
    def computed_at = nil
    def claims = []
    def claim_breakdown = []
    def tier_display_names = []
    def tier_display_name = nil

    # PricingSnapshot interface (domain §6.2)
    def target = nil
    def target_kind = nil
    def target_id = nil
    def price_basis = nil
    def beds_occupied = nil
    def bed_capacities = []
    def accommodation_type = nil
    def flat_rate_override_applied = false
    def base_pricing = nil
    def member_discount = nil
    def member_discount_tier_display_names = []
    def overrides_applied = []
    def nights = []
    def night_breakdown = []
    def subtotal = nil
    def member_discount_total = nil
    def override_discount_total = nil
    def total = nil
    def currency = nil
    def flat_rate_override_amount = nil

    # CancellationPolicySnapshot interface (domain §6.3)
    def applied_rule_id = nil
    def applied_rule_name = nil
    def applied_rule_description = nil
    def matched_via = nil
    def days_until_check_in = nil
    def computed_refund_pct = nil
    def refund_amount = nil
    def actual_refund_pct = nil
    def override_reason = nil
    def overridden? = false
  end
end
