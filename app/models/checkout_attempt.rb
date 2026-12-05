# One provider Checkout Session attempt
# (architecture/12-payment-confirmation-states.md §5.2).
#
# Provider truth is monotonic. Booking application is a second dimension that
# only a paid attempt can enter. Keeping them apart is what lets the return
# page, the webhook, and the sweep converge without guessing.
class CheckoutAttempt < ApplicationRecord
  OUTCOME_RANK = {
    "pending" => 0,
    "failed" => 1,
    "expired" => 1,
    "paid" => 2
  }.freeze

  enum :provider, {
    stub: 0,
    stripe: 1,
    fake: 2
  }, prefix: true

  enum :provider_status, {
    open: 0,
    complete: 1,
    expired: 2
  }, prefix: true

  enum :payment_status, {
    unpaid: 0,
    paid: 1,
    no_payment_required: 2
  }, prefix: true

  enum :outcome, {
    pending: 0,
    paid: 1,
    failed: 2,
    expired: 3
  }, prefix: true

  enum :application, {
    pending: 0,
    applied: 1,
    unapplied: 2,
    reversed: 3
  }, prefix: true

  enum :application_reason, {
    duplicate: 0,
    hold_expired: 1,
    not_payable: 2,
    cancelled: 3,
    abandoned: 4,
    amount_mismatch: 5
  }, prefix: true

  belongs_to :booking
  belongs_to :payment, optional: true

  validates :session_id, presence: true
  validates :session_id, uniqueness: { scope: :provider }

  scope :live, -> { where(superseded_at: nil) }

  # The one live attempt for this booking, if any.
  def self.live_for(booking)
    where(booking: booking, superseded_at: nil).order(:created_at).last
  end

  def provider_session_open?
    provider_status_open? && !provider_expired?
  end

  def paid?
    outcome_paid?
  end

  def provider_expired?
    provider_expires_at.present? && provider_expires_at <= Time.current
  end

  def terminal?
    !outcome_pending?
  end

  # Records a provider snapshot under the attempt lock. The outcome only
  # moves up the rank. A paid event always wins, because money outranks a
  # stale failure or expiry delivery; that contradiction is alerted.
  #
  # @param snapshot [Payments::CheckoutSession]
  def record_snapshot!(snapshot)
    new_payment_status = snapshot.payment_status.presence || payment_status
    # Paid is terminal provider truth; a stale failure delivery that says
    # `unpaid` cannot take it back.
    new_payment_status = "paid" if payment_status_paid? && new_payment_status == "unpaid"

    attrs = {
      provider_status: snapshot.status.presence || provider_status,
      payment_status: new_payment_status,
      payment_intent_id: snapshot.payment_intent_id.presence || payment_intent_id,
      provider_amount: snapshot.amount_total.nil? ? provider_amount : snapshot.amount_total,
      provider_currency: snapshot.currency.presence || provider_currency,
      provider_expires_at: snapshot.expires_at.presence || provider_expires_at
    }

    candidate = outcome_from(snapshot)
    event_id = snapshot.event_id.presence

    if rank(candidate) > rank(outcome)
      attrs[:outcome] = candidate
      attrs[:last_event_id] = event_id if event_id
      Payments::Alert.contradiction(self, from: outcome, to: candidate) if contradiction?(candidate)
    elsif rank(candidate) == rank(outcome)
      attrs[:last_event_id] = event_id if event_id
      Payments::Alert.contradiction(self, from: outcome, to: candidate) if contradiction?(candidate)
    elsif contradiction?(candidate)
      # A lower-ranked delivery never overwrites a terminal outcome.
      Payments::Alert.contradiction(self, from: outcome, to: candidate)
    end

    update!(attrs)
  end

  # The provider says the session does not exist. This is terminal for the
  # attempt unless a paid event already landed.
  def record_not_found!
    with_lock do
      update!(
        provider_status: :expired,
        outcome: (paid? ? :paid : :expired)
      )
    end
    self
  end

  private

  def outcome_from(snapshot)
    return :failed if snapshot.event_type == "checkout.session.async_payment_failed"
    return :paid if snapshot.payment_status == "paid"
    return :expired if snapshot.status == "expired"
    return :expired if snapshot.status.nil? && snapshot.event_type == "checkout.session.expired"

    :pending
  end

  def rank(value)
    OUTCOME_RANK.fetch(value.to_s, 0)
  end

  def contradiction?(candidate)
    terminal? && candidate.to_s != outcome.to_s
  end
end
