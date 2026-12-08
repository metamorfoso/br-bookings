module Admin
  # Corrects the four fields an admin may safely edit after submission
  # (architecture/13 section 4.10). Priced inputs and status are not here.
  class UpdateBookingDetails
    FIELDS = %i[contact_name contact_email contact_phone special_notes].freeze

    def initialize(booking, admin:, attributes:)
      @booking = booking
      @admin = admin
      @attributes = attributes.to_h.symbolize_keys.slice(*FIELDS)
    end

    attr_reader :booking, :admin, :attributes

    def call
      raise BookingStateError, "Drafts are not edited from the admin." if booking.draft?

      booking.with_audit_actor(kind: "admin", identifier: admin.id) do
        booking.update!(attributes)
      end

      booking
    end
  end
end
