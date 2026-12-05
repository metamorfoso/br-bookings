module Payments
  # The one reconciliation path for an attempt
  # (architecture/12-payment-confirmation-states.md §7.1).
  #
  # The return page, the webhook, the stub create action, and the periodic
  # job all call this. It is idempotent. Provider truth is recorded under the
  # attempt lock; application is a separate step and only runs for a paid
  # attempt.
  class ReconcileAttempt
    def initialize(attempt, snapshot: nil, provider: Payments.provider)
      @attempt = attempt
      @snapshot = snapshot
      @provider = provider
    end

    attr_reader :attempt, :provider

    # @return [CheckoutAttempt, nil]
    def call
      return if attempt.nil?

      snapshot = @snapshot || retrieve_snapshot
      return attempt.record_not_found! if snapshot.nil?

      attempt.with_lock do
        attempt.record_snapshot!(snapshot)
      end

      Payments::ApplyPaidAttempt.new(attempt).call if attempt.reload.paid?
      attempt
    end

    private

    def retrieve_snapshot
      # The stub has no provider state of its own on the return path; its
      # stored snapshot is already the truth. Only the webhook brings a new
      # one.
      return snapshot_from_attempt if attempt.provider_stub?

      provider.retrieve_session(session_id: attempt.session_id)
    end

    def snapshot_from_attempt
      status = attempt.provider_status
      if attempt.outcome_pending? && attempt.provider_expires_at.present? && attempt.provider_expires_at <= Time.current
        status = "expired"
      end

      Payments::CheckoutSession.new(
        id: attempt.session_id,
        status: status,
        payment_status: attempt.payment_status,
        payment_intent_id: attempt.payment_intent_id,
        amount_total: attempt.provider_amount,
        currency: attempt.provider_currency,
        expires_at: attempt.provider_expires_at
      )
    end
  end
end
