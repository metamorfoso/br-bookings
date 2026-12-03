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

    # The truthful status copy required by D10: no payment exists in this
    # slice, so nothing may say "confirmed" unless it is.
    def status_copy(booking)
      case booking.status
      when "pending_payment"
        "Your beds are held until #{booking.pending_expires_at&.to_fs(:long)}. " \
          "No payment has been taken yet."
      when "pending_admin_approval"
        "Your whole-lodge request has been received and is awaiting approval. " \
          "Your beds are held."
      when "confirmed"
        "Your booking is confirmed."
      when "cancelled"
        "This booking has been cancelled."
      when "abandoned"
        "This hold has expired."
      else
        "This booking is not available through this link."
      end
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

    def self_service_reasons
      BookingCanceller::SELF_SERVICE_REASONS.map do |reason|
        [ reason.humanize, reason ]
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
  end
end
