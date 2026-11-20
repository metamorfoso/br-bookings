# Seed data for the member discount tiers (domain §3.14).
#
# Credit ranges are half-open: a tier covers [min_credits, max_credits).
# `min_credits` is inclusive and `max_credits` is exclusive, so:
#
#   non_member  [0, 0)   — no claimed credits at all
#   RM30        [1, 2)
#   RM40        [2, 4)
#   RM50        [4, 6)
#   RM60        [6, 8)
#   RM70        [8, 10)
#   RM80        [10, ∞)
#
# The ranges must not overlap. `non_member` covers an empty range and
# `RM30` therefore starts at 1, not 0 — otherwise a member claiming zero
# credits would match both `non_member` (0%) and `RM30` (5%), and the
# `min_credits DESC` tie-break would not separate them.
#
# Every field, including the prose descriptions, stays fully admin-editable.
# The descriptions are sample text, not system constants.

module Seeds
  MEMBER_DISCOUNTS = [
    {
      code: "non_member",
      display_name: "Non-member",
      description: "Not a member of the club, so no member discount applies.",
      min_credits: 0,
      max_credits: 0,
      percentage: 0,
      priority: 0
    },
    {
      code: "RM30",
      display_name: "0 days work party",
      description: "You're a member, so you get 5% off.",
      min_credits: 1,
      max_credits: 2,
      percentage: 5,
      priority: 1
    },
    {
      code: "RM40",
      display_name: "2 days work party",
      description: "You've done 2 working bee days this year — that's 10% off.",
      min_credits: 2,
      max_credits: 4,
      percentage: 10,
      priority: 2
    },
    {
      code: "RM50",
      display_name: "4 days work party",
      description: "You've done 4 working bee days this year — that's 20% off.",
      min_credits: 4,
      max_credits: 6,
      percentage: 20,
      priority: 3
    },
    {
      code: "RM60",
      display_name: "6 days work party",
      description: "You've done 6 working bee days this year — that's 30% off.",
      min_credits: 6,
      max_credits: 8,
      percentage: 30,
      priority: 4
    },
    {
      code: "RM70",
      display_name: "8 days work party",
      description: "You've done 8 working bee days this year — that's 40% off.",
      min_credits: 8,
      max_credits: 10,
      percentage: 40,
      priority: 5
    },
    {
      code: "RM80",
      display_name: "10+ days work party",
      description: "Thanks for all your help — 10+ working bee days earns you 50% off.",
      min_credits: 10,
      max_credits: nil,
      percentage: 50,
      priority: 6
    }
  ].freeze

  # The two fixed accommodation type codes (domain §3.2).
  ACCOMMODATION_TYPES = [
    {
      code: "catered",
      label: "Catered",
      description: "Meals provided as part of the stay."
    },
    {
      code: "self_catered",
      label: "Self-catered",
      description: "You cook for yourself; kitchen facilities are provided."
    }
  ].freeze

  # The three default cancellation policy rules (domain §3.15).
  #
  # `days_before_check_in_min` is inclusive; `days_before_check_in_max` is
  # exclusive. A null max means "no upper limit".
  CANCELLATION_POLICY_RULES = [
    {
      name: "Full refund (14+ days out)",
      description: "Cancel more than 14 days before arrival and you get your money back in full.",
      days_before_check_in_min: 14,
      days_before_check_in_max: nil,
      refund_percentage: 100,
      priority: 0
    },
    {
      name: "Half refund (7–13 days out)",
      description: "Cancel between 7 and 13 days before arrival and half your booking comes back to you.",
      days_before_check_in_min: 7,
      days_before_check_in_max: 14,
      refund_percentage: 50,
      priority: 1
    },
    {
      name: "No refund (<7 days out)",
      description: "Cancellations less than 7 days before arrival are not refunded, as we may have turned away another guest.",
      days_before_check_in_min: 0,
      days_before_check_in_max: 7,
      refund_percentage: 0,
      priority: 2
    }
  ].freeze

  # The date the seeded rules become effective. The club's discount and
  # cancellation rules predate the system, so the seeded rows are open-ended
  # from the beginning of time.
  VALID_FROM = Date.new(2000, 1, 1).freeze

  # ---------------------------------------------------------------------
  # The demo lodge
  # ---------------------------------------------------------------------
  #
  # A worked example of a lodge, so a fresh deployment has something real
  # to book against and the test suite exercises the shape a deployment
  # would have.
  #
  # The bed mix is chosen to make the allocation rules observable:
  #
  # - two `bunk` beds and a `double`, so a request for "one double and two
  #   bunks" can be fulfilled and the smallest-capacity-first rule can be
  #   seen within a kind;
  # - two `double` beds with *different* capacities (2 and 3), so
  #   "smallest capacity first within a kind" has something to choose
  #   between (domain §4.6);
  # - a `triple`, so a party that does not fit is refused rather than
  #   silently upgraded (domain §11.16).
  DEMO_LODGE = {
    name: "Demo Lodge",
    description: "The lodge the seeded data belongs to. A worked example of a " \
                 "lodge with a mix of bed kinds, so a fresh install has " \
                 "something to book against.",
    street: "1 Example Road",
    city: "Auckland",
    postcode: "1010",
    region: "Auckland",
    country: "New Zealand"
  }.freeze

  DEMO_BEDS = [
    { kind: "bunk", label: "Bunk 1", capacity: 1 },
    { kind: "bunk", label: "Bunk 2", capacity: 1 },
    { kind: "double", label: "Double 1", capacity: 2 },
    { kind: "double", label: "Double 2", capacity: 3 },
    { kind: "triple", label: "Triple 1", capacity: 3 }
  ].freeze

  # The rate card for the demo lodge. Both bases are configured, so a
  # bed-kind booking and a whole-lodge booking can both be priced
  # (domain §3.7). A basis with no cell is *not priceable*.
  DEMO_PRICING_TABLE = {
    name: "Demo Lodge rates",
    cells: {
      "bed" => { "weekday" => 70.0, "saturday" => 80.0 },
      "lodge" => { "weekday" => 600.0, "saturday" => 700.0 }
    }
  }.freeze

  # The demo lodge sells both products: individual beds and the whole
  # lodge (domain §3.6a).
  DEMO_POLICY = {
    allows_whole_target: true,
    allows_bed_target: true
  }.freeze
end
