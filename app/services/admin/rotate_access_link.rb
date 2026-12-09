module Admin
  # Rotates a booking's bearer token so the admin can give the guest a fresh
  # access link. The previous link stops working immediately
  # (architecture/13 section 4.9).
  class RotateAccessLink
    def initialize(booking, admin:)
      @booking = booking
      @admin = admin
    end

    attr_reader :booking, :admin

    # @return [String] the raw token, shown once
    def call
      raise BookingStateError, "A draft has no access link." if booking.draft?

      booking.with_audit_actor(kind: "admin", identifier: admin.id) do
        booking.rotate_confirmation_token!
      end
    end
  end
end
