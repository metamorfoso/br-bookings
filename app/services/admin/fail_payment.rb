module Admin
  # Marks a pending payment as not received, releases the beds, and records
  # why (architecture/13 section 4.7).
  class FailPayment
    def initialize(booking, admin:, reason:, notes: nil)
      @booking = booking
      @admin = admin
      @reason = reason.to_s.strip
      @notes = notes.to_s.strip
    end

    attr_reader :booking, :admin, :reason, :notes

    def call
      booking.with_lock do
        booking.reload
        raise BookingStateError, "Only a booking awaiting payment can be marked not received." unless booking.pending_payment?

        booking.with_audit_actor(kind: "admin", identifier: admin.id) do
          BookingReleaser.new(booking).abandon!
          booking.record_event(:payment_failed, notes: event_note)
        end
      end

      booking
    end

    private

    def event_note
      [ reason.presence, notes.presence ].compact.join(". ").presence
    end
  end
end
