module Admin
  # Read-only price for a sample stay (architecture/13 section 4.11). It
  # runs the same quote path as the public form, so a rate card can be
  # checked before it is published.
  class PriceCheckerController < BaseController
    layout "admin"

    def show
      @lodges = Lodge.order(:name)
      @accommodation_types = AccommodationType.order(:label)
      return render_empty if @lodges.empty?

      @lodge = Lodge.find_by(id: params[:lodge_id]) || @lodges.first
      @start_date = parse_date(params[:start_date]) || (Time.zone.today + 7)
      @end_date = parse_date(params[:end_date]) || (@start_date + 2)
      @bed_count = params[:bed_count].presence || 1
      @member = params[:member] == "1"
      @credits = params[:credits].presence
      @accommodation_type = AccommodationType.find_by(id: params[:accommodation_type_id])

      @quote = quote
    rescue BookingServiceError, PricingServiceError => e
      @error = e.message
    end

    private

    def quote
      booking = Booking.new(
        lodge: @lodge,
        booking_kind: "bed",
        price_basis: "bed",
        bed_count: @bed_count,
        start_date: @start_date,
        end_date: @end_date,
        is_member_booking: @member,
        accommodation_type: @accommodation_type
      )

      if @member && @credits.present?
        booking.credit_claims.build(credits: @credits, bed_count: @bed_count)
      end

      Pricing::Quote.new(booking).call
    end

    def parse_date(value)
      return nil if value.blank?

      Date.iso8601(value.to_s)
    rescue Date::Error, TypeError
      nil
    end

    def render_empty
      render :empty
    end
  end
end
