# The shape of `Booking.pricing_snapshot` as specified in domain §6.2,
# version 2.
#
# The top-level keys are the same as version 1. The change is inside
# `member_discount`, which now carries one row per work-party credit group
# (`claims`) plus the blended `effective_percentage`, so a booking made for
# a family still explains how its discount was reached.
#
# Records written under version 1 keep parsing against `PricingSnapshotV1`.
module Snapshots
  class PricingSnapshotV2 < PricingSnapshotV1
    # Same top-level and per-night keys as version 1; the reader for those
    # is inherited unchanged. Only the `member_discount` payload differs,
    # and it is opaque to this reader.
    def member_discount_tier_display_names
      Array(member_discount&.dig("claims"))
        .filter_map { |claim| claim["tier_display_name"] }
        .uniq
    end
  end
end
