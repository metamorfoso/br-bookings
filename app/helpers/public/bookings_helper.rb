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

    # The label for one bed in the per-bunk work-party picker. Beds of the
    # same kind are numbered only when there is more than one, so a single
    # queen reads "Queen" rather than "Queen 1 of 1".
    def bed_slot_label(kind, index, total)
      label = "#{bed_kind_label(kind).capitalize} #{index + 1}"
      total > 1 ? "#{label} of #{total}" : label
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

    # The page heading states what the page is showing. When a payment is
    # being projected, the payment state wins over the booking row: the
    # booking is still pending while the panel says "Payment received".
    def booking_page_heading(booking, payment_status)
      return payment_state_heading(payment_status.state) if payment_status.present?

      case booking.status
      when "pending_payment" then "Booking not confirmed"
      when "pending_admin_approval" then "Awaiting approval"
      when "confirmed" then "Booking confirmed"
      when "cancelled" then "Booking cancelled"
      when "abandoned" then "Hold expired"
      else "Your booking"
      end
    end

    def payment_resumable?(booking)
      Payments.session_window_open?(booking)
    end

    # The hint shown in place of the date-dependent choice controls.
    def availability_notice(availability)
      return "Check the dates above to see availability." if availability.errors.any?
      return "Choose your check-in and check-out dates." unless availability.dates_chosen?
      return "#{availability.lodge.name} is not taking bookings for those dates." unless availability.any_offer?

      "No rooms or beds are available for those dates. Try another date range."
    end

    # The summary is a price when the range is bookable, otherwise it says
    # why there is no price yet.
    def booking_summary_message(bookable, availability, form)
      return form.message if bookable
      return nil if availability.errors.any?
      return "Choose your dates to see a price." unless availability.dates_chosen?

      availability_notice(availability)
    end

    def booking_bed_mix(booking)
      if booking.booking_kind == "lodge"
        "Whole lodge"
      elsif booking.booking_kind == "room"
        booking.room ? "Room: #{booking.room.name}" : "Room"
      else
        requests = booking.bed_requests.order(:bed_kind)
        if requests.any?
          requests.map { |row| "#{row.bed_count} × #{bed_kind_label(row.bed_kind)}" }.join(", ")
        else
          "#{booking.bed_count} #{booking.bed_count == 1 ? 'bed' : 'beds'}"
        end
      end
    end

    def booking_unit_summary(booking)
      if booking.booking_kind == "room"
        "1 room#{booking.room ? " (#{booking.room.name})" : ''}"
      else
        pluralize(booking.bed_count, "bed")
      end
    end

    def cancellation_copy(preview)
      if preview.no_payment_taken?
        "No payment has been taken, so cancelling releases your beds with no refund due."
      elsif preview.refund_due?
        "Cancelling now refunds #{money(preview.actual_refund_amount)} " \
          "(#{number_to_percentage(preview.actual_refund_pct, precision: 0)} " \
          "of what you paid)."
      else
        "Cancelling now is allowed, but no refund is due under the policy."
      end
    end

    private

    def payment_state_heading(state)
      case state
      when :confirmed then "Booking confirmed"
      when :finished then "Booking complete"
      when :capture_pending then "Payment received"
      when :refunded then "Payment refunded"
      when :paid_unapplied then "Payment received, booking not confirmed"
      when :cancelled then "Booking cancelled"
      when :payment_failed then "Payment failed"
      when :expired then "Hold expired"
      when :provider_unavailable then "Payment status unavailable"
      when :processing then "Payment processing"
      when :not_completed then "Payment not completed"
      when :unknown then "Payment status unknown"
      else "Your booking"
      end
    end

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
