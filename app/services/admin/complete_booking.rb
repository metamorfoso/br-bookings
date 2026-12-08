module Admin
  # Marks a confirmed stay completed once its end date has passed. There is
  # no completion sweep yet (architecture/13 D11).
  class CompleteBooking
    def initialize(booking, admin:)
      @booking = booking
      @admin = admin
    end

    attr_reader :booking, :admin

    def call
      booking.with_lock do
        booking.reload
        unless booking.confirmed? && booking.end_date <= Time.zone.today
          raise BookingStateError, "Only a confirmed stay that has ended can be completed."
        end

        booking.with_audit_actor(kind: "admin", identifier: admin.id) do
          booking.complete!
        end
      end

      booking
    end
  end
end
