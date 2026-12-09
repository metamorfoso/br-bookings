module Admin
  # Read-only counts and short lists for the admin dashboard
  # (architecture/13 section 4.2, scoped to the per-bed slice).
  class Dashboard
    LIMIT = 5

    def awaiting_payment
      @awaiting_payment ||= Booking.where(status: :pending_payment)
                                   .includes(:lodge)
                                   .order(:pending_expires_at, :created_at)
                                   .limit(LIMIT)
    end

    def awaiting_payment_count
      Booking.where(status: :pending_payment).count
    end

    def arrivals
      @arrivals ||= Booking.where(status: :confirmed)
                           .where(start_date: Time.zone.today..(Time.zone.today + 7.days))
                           .includes(:lodge)
                           .order(:start_date, :created_at)
                           .limit(LIMIT)
    end

    def arrivals_count
      Booking.where(status: :confirmed)
             .where(start_date: Time.zone.today..(Time.zone.today + 7.days))
             .count
    end

    def holds_expiring
      @holds_expiring ||= Booking.where(status: :pending_payment)
                                 .where(pending_expires_at: Time.current..(1.hour.from_now))
                                 .includes(:lodge)
                                 .order(:pending_expires_at)
    end

    def unapplied_attempts
      @unapplied_attempts ||= CheckoutAttempt.application_unapplied
                                             .includes(booking: :lodge)
                                             .order(updated_at: :desc)
                                             .limit(LIMIT)
    end

    def unapplied_count
      CheckoutAttempt.application_unapplied.count
    end

    def closures_starting
      @closures_starting ||= LodgeClosure.where(date: Time.zone.today..(Time.zone.today + 7.days))
                                         .includes(:lodge, :bed)
                                         .order(:date)
                                         .limit(LIMIT)
    end

    def recent_events
      @recent_events ||= BookingEvent.ordered.reverse_order.includes(:booking).limit(10)
    end
  end
end
