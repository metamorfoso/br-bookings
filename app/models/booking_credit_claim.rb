# A number of beds claiming one work-party credit tier (domain §3.14).
#
# A booking for a family can carry several claims, so each person's work
# party days price their own bed. The rows are written together with the
# booking and never change afterwards; a pricing failure rolls them back
# with the draft.
#
# `credits` is the tier's `min_credits`, not the raw number of days worked
# (the form lets a member claim a tier code). Pricing resolves the tier
# again from the credits, the same way the single-claim booking always did.
class BookingCreditClaim < ApplicationRecord
  belongs_to :booking

  validates :bed_count, numericality: { only_integer: true, greater_than: 0 }
  validates :credits, numericality: { only_integer: true, greater_than: 0 }
end
