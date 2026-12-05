module Public
  # Presentation helpers for the public booking flow. Money always comes
  # from `Pricing::Amounts`, so formatting matches the persisted totals.
  module BookingsHelper
    def money(amount)
      "NZ$ #{Pricing::Amounts.format(amount)}"
    end

    def money_value(amount)
      Pricing::Amounts.format(amount)
    end

    def bed_kind_label(kind)
      kind.to_s.humanize.downcase
    end

    # The truthful status copy. A pending booking has no booking-level
    # payment truth of its own: the payment panel projects the latest
    # CheckoutAttempt state.
    def status_copy(booking)
      case booking.status
      when "pending_payment"
        "Your booking is not confirmed yet."
      when "pending_admin_approval"
        "Your whole-lodge request has been received and is awaiting approval. " \
          "Your beds are held. We will contact you at #{booking.contact_email}."
      when "confirmed"
        # Staged for the email rollout; keep in sync with the confirmation
        # mailer when it ships.
        "Your booking is confirmed. We've emailed your booking details and a " \
          "link to this page to #{booking.contact_email}."
      when "cancelled"
        "This booking was cancelled."
      when "abandoned"
        "This hold has expired. Start again to book these dates."
      else
        "This booking is not available through this link."
      end
    end

    def payment_resumable?(booking)
      Payments.session_window_open?(booking)
    end

    def booking_bed_mix(booking)
      if booking.booking_kind == "lodge"
        "Whole lodge"
      else
        requests = booking.bed_requests.order(:bed_kind)
        if requests.any?
          requests.map { |row| "#{row.bed_count} × #{bed_kind_label(row.bed_kind)}" }.join(", ")
        else
          "#{booking.bed_count} #{booking.bed_count == 1 ? 'bed' : 'beds'}"
        end
      end
    end

    def cancellation_copy(preview)
      if preview.no_payment_taken?
        "No payment has been taken, so cancelling releases your beds with no refund due."
      elsif preview.refund_due?
        "Cancelling now refunds #{money(preview.actual_refund_amount)} " \
          "(#{preview.actual_refund_pct.to_f}% of what you paid)."
      else
        "Cancelling now is allowed, but no refund is due under the policy."
      end
    end

    private

    def pending_payment_copy(booking)
      expires = booking.pending_expires_at&.to_fs(:long)

      if booking.pending_expires_at.blank? || booking.pending_expires_at <= Time.current
        return "This hold has expired. Start again to book these dates."
      end

      if payment_resumable?(booking)
        "Your beds are held until #{expires}. Payment has not been started yet."
      else
        "This hold expires at #{expires}. Start again to book these dates."
      end
    end
  end
end
