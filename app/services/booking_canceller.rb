# Cancels a submitted booking and writes its permanent record (domain
# §4.7, §3.11, §3.15, §6.3).
#
# A draft is not cancellable; it is discarded by `DraftDiscarder`. This
# service handles the three states that hold a real request:
# `pending_payment`, `pending_admin_approval`, and `confirmed`.
#
# ## One transaction
#
# The cancellation row, the refund payment, the bed release, the status
# transition, and the audit events are written together. A failure at any
# step leaves the booking untouched.
#
# ## Audit ordering
#
# `BookingReleaser#cancel!` records `cancelled` then `beds_released`;
# `BookingCanceller` appends `refund_processed` when money moves. The
# whole sequence runs inside `with_audit_actor`, so an admin cancellation
# is attributed to the admin rather than to the guest/member.
class BookingCanceller
  CANCELLABLE_STATES = %w[pending_payment pending_admin_approval confirmed].freeze
  SELF_SERVICE_REASONS = %w[guest_requested member_no_longer_traveling other].freeze

  attr_reader :booking, :actor, :reason, :explanation,
              :actual_refund_pct, :override_reason, :expected_refund_amount

  # @param booking [Booking]
  # @param actor [Symbol, AdminUser] :self_service or the acting admin
  # @param reason [String, Symbol] a BookingCancellation reason
  # @param explanation [String, nil] required for `other`
  # @param actual_refund_pct [Numeric, nil] admin override
  # @param override_reason [String, nil] required when the override changes
  #   the amount
  # @param expected_refund_amount [Numeric, nil] the figure the booker saw
  def initialize(booking, actor:, reason:, explanation: nil, actual_refund_pct: nil,
                 override_reason: nil, expected_refund_amount: nil)
    @booking = booking
    @actor = actor
    @reason = reason
    @explanation = explanation
    @actual_refund_pct = actual_refund_pct
    @override_reason = override_reason
    @expected_refund_amount = expected_refund_amount
  end

  # @return [BookingCancellation]
  def call
    cancellation = nil

    booking.with_lock do
      # The permanent cancellation row is checked first: a reversed booking
      # is confirmed again but still carries its original record, and a
      # second cancellation must say so rather than look like a state error.
      guard_duplicate!
      guard_state!
      guard_deadline!
      guard_actor!
      guard_reason!
      guard_override!

      refund = Cancellation::RefundCalculator.new(
        booking,
        actual_refund_pct: actual_refund_pct,
        override_reason: override_reason
      ).call

      guard_override_reason!(refund)
      guard_expected_amount!(refund)

      snapshot = Cancellation::SnapshotBuilder.new(refund).call
      cancellation = create_cancellation!(refund, snapshot)
      payment = create_refund_payment!(refund)
      cancellation.update!(refund_payment_id: payment.id) if payment

      with_actor_audit do
        BookingReleaser.new(booking).cancel!
        record_refund_event!(refund, payment) if payment
      end

      booking.update!(pending_expires_at: nil) if booking.pending_expires_at.present?
    end

    Payments::ExpireOpenAttempts.call(booking)

    cancellation
  end

  private

  def self_service?
    actor == :self_service
  end

  def admin_actor?
    actor.is_a?(AdminUser)
  end

  def guard_state!
    return if CANCELLABLE_STATES.include?(booking.status)

    raise CancellationNotAllowed.new(booking: booking)
  end

  def guard_deadline!
    return if Time.zone.today <= booking.start_date

    raise CancellationDeadlinePassed.new(booking: booking)
  end

  def guard_duplicate!
    return if booking.booking_cancellation.nil?

    raise CancellationAlreadyExists.new(booking: booking)
  end

  def guard_actor!
    return if self_service? || admin_actor?

    raise ArgumentError, "actor must be :self_service or an AdminUser"
  end

  def guard_reason!
    reason_string = reason.to_s

    unless BookingCancellation.reasons.key?(reason_string)
      raise CancellationReasonNotPermitted.new(booking: booking, reason: reason)
    end

    return unless self_service?
    return if SELF_SERVICE_REASONS.include?(reason_string)

    raise CancellationReasonNotPermitted.new(booking: booking, reason: reason)
  end

  def guard_override!
    return if actual_refund_pct.nil?
    raise RefundOverrideNotPermitted.new(booking: booking) unless admin_actor?
    raise RefundOverrideNotPermitted.new(booking: booking) unless booking.confirmed?
  end

  def guard_override_reason!(refund)
    return unless refund.overridden?
    return if override_reason.present?

    raise RefundOverrideReasonRequired.new(booking: booking)
  end

  def guard_expected_amount!(refund)
    return if expected_refund_amount.nil?

    expected = Pricing::Amounts.round(expected_refund_amount)
    return if expected == refund.actual_refund_amount

    raise RefundChanged.new(expected: expected, actual: refund.actual_refund_amount)
  end

  def create_cancellation!(refund, snapshot)
    BookingCancellation.create!(
      booking: booking,
      reason: reason,
      explanation: explanation,
      cancelled_by_kind: admin_actor? ? "admin" : "self_service",
      cancelled_by_admin: admin_actor? ? actor : nil,
      policy_snapshot: snapshot,
      policy_snapshot_version: 1,
      actual_refund_pct: refund.actual_refund_pct,
      actual_refund_amount: refund.actual_refund_amount,
      cancelled_at: Time.current
    )
  end

  def create_refund_payment!(refund)
    return nil unless refund.refund_due?

    processor = booking.applied_charge&.processor || "stub"

    Payment.create!(
      booking: booking,
      kind: :refund,
      status: :succeeded,
      processor: processor,
      amount: -refund.actual_refund_amount,
      currency: booking.currency,
      stub_reason: processor == "stub" ? "cancellation refund (stub)" : nil,
      raw_response: { "reason" => "cancellation refund", "processor" => processor },
      processed_at: Time.current
    )
  end

  def with_actor_audit(&block)
    if admin_actor?
      booking.with_audit_actor(kind: "admin", identifier: actor.id, &block)
    else
      block.call
    end
  end

  def record_refund_event!(refund, payment)
    booking.record_event(
      :refund_processed,
      diff: {
        "refund_amount" => { "new" => Pricing::Amounts.format(refund.actual_refund_amount) },
        "actual_refund_pct" => { "new" => refund.actual_refund_pct.to_f },
        "payment_id" => { "new" => payment.id }
      }
    )
  end
end
