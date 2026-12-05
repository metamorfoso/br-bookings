module Payments
  # Operational alerts for the cases a guest must not be left to discover
  # (architecture/12-payment-confirmation-states.md §5.4, §5.5, §12 step 14).
  #
  # v1 logs at error level and emits a metric. A proper admin queue lands
  # later (D3); nothing here requires one.
  module Alert
    class << self
      def unapplied(attempt, reason:)
        Rails.logger.error(
          "[payments] unapplied charge attempt=#{attempt.id} " \
          "booking=#{attempt.booking_id} reason=#{reason} " \
          "reference=#{attempt.booking&.reference}"
        )
        ActiveSupport::Notifications.instrument(
          "payments.charge_unapplied",
          attempt_id: attempt.id,
          booking_id: attempt.booking_id,
          reason: reason.to_s,
          reference: attempt.booking&.reference
        )
      end

      def contradiction(attempt, from:, to:)
        Rails.logger.error(
          "[payments] contradictory provider event attempt=#{attempt.id} " \
          "from=#{from} to=#{to} event=#{attempt.last_event_id}"
        )
        ActiveSupport::Notifications.instrument(
          "payments.contradiction",
          attempt_id: attempt.id,
          from: from.to_s,
          to: to.to_s
        )
      end
    end
  end
end
