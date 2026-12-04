# Payment record (domain §3.17). Stub processor in v1; Stripe later.
#
# The core never asks *how* a payment was processed; it only asks whether
# status == succeeded. The processor field is metadata for debugging.
class Payment < ApplicationRecord
  enum :kind, {
    charge: 0,
    refund: 1,
    partial_refund: 2
  }, prefix: true

  enum :status, {
    pending: 0,
    succeeded: 1,
    failed: 2,
    refunded: 3,
    partially_refunded: 4
  }, prefix: true

  enum :processor, {
    stub: 0,
    stripe: 1
  }, prefix: true

  belongs_to :booking
  # The cancellation row that points at this payment. The foreign key lives
  # on `booking_cancellations`, so this is a `has_one`, not a `belongs_to`.
  has_one :refunded_by_cancellation, class_name: "BookingCancellation",
                                      foreign_key: :refund_payment_id,
                                      inverse_of: :refund_payment

  validates :amount, numericality: true
  validates :currency, presence: true
  validate :amount_sign_matches_kind

  scope :charges, -> { where(kind: "charge") }
  scope :refunds, -> { where(kind: %w[refund partial_refund]) }
  scope :succeeded, -> { where(status: "succeeded") }

  private

  # Money moves in one direction per row: a charge is positive, a refund is
  # negative (architecture/10-payments-plan.md §8). The cancellation writer
  # already negates the refund, so this catches a wrong-signed write before
  # it reaches the ledger.
  def amount_sign_matches_kind
    return if amount.nil?

    if kind_charge?
      errors.add(:amount, "must be greater than 0") unless amount.positive?
    elsif kind_refund? || kind_partial_refund?
      errors.add(:amount, "must be less than 0") unless amount.negative?
    end
  end
end
