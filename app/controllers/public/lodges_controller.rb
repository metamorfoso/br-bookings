module Public
  # The lodge list and the availability page (architecture/09-public-booking-flow-plan.md §4).
  class LodgesController < BaseController
    before_action :set_no_cache_headers, only: :availability

    def index
      @lodges = Lodge.where(active: true).order(:name)
    end

    def availability
      @lodge = Lodge.where(active: true).find(params[:id])
      @availability = LodgeAvailability.new(
        lodge: @lodge,
        start_date: params[:start_date],
        end_date: params[:end_date]
      )

      # Reuse the nonce across date and bed changes so the hidden value in
      # the browser never goes stale. A successful submit deletes it.
      session[:booking_nonce] ||= SecureRandom.urlsafe_base64(16)

      @form_available = @availability.bookable?
      build_booking_form

      respond_to do |format|
        format.html
        format.turbo_stream { render_dates_refresh }
      end
    end

    private

    def build_booking_form
      form_params = defaults_for(booking_params.to_h).merge(booking_params.to_h)

      if @availability.dates_chosen?
        form_params[:start_date] = @availability.start_date.iso8601 if form_params[:start_date].blank?
        form_params[:end_date] = @availability.end_date.iso8601 if form_params[:end_date].blank?
      end

      form_params = fit_room_to_availability(form_params)

      @form = BookingForm.new(
        lodge: @lodge,
        member_verified: member_verified?,
        params: form_params
      )
      @form.review if @form_available
    end

    def fit_room_to_availability(form_params)
      return form_params unless form_params[:booking_kind] == "room"

      selected_id = form_params[:room_id].presence
      return form_params if selected_id.blank?

      selected = @availability.rooms.find { |row| row[:room].id.to_s == selected_id.to_s }
      return form_params if selected && selected[:free] != false

      replacement = @availability.rooms.find { |row| row[:free] != false }
      form_params.merge(room_id: replacement ? replacement[:room].id : nil)
    end

    # Replace only the parts that depend on the dates or their availability.
    # The date inputs, contact fields, and stay fields stay in the DOM, so
    # focus and everything the guest has typed survive.
    def render_dates_refresh
      if @form_available && @form.present?
        render turbo_stream: [
          turbo_stream.replace(
            "booking-choice",
            partial: "public/bookings/choice",
            locals: { form: @form, availability: @availability }
          ),
          turbo_stream.replace(
            "booking-terms",
            partial: "public/bookings/cancellation_terms",
            locals: { terms: @form.cancellation_terms }
          ),
          turbo_stream.replace(
            "booking-summary",
            partial: "public/bookings/summary",
            locals: summary_locals_for(@form)
          )
        ]
      else
        message = dates_refresh_message

        render turbo_stream: [
          turbo_stream.replace(
            "booking-choice",
            partial: "public/bookings/choice",
            locals: { form: @form, availability: @availability }
          ),
          turbo_stream.replace(
            "booking-terms",
            partial: "public/bookings/cancellation_terms",
            locals: { terms: [] }
          ),
          turbo_stream.replace(
            "booking-summary",
            partial: "public/bookings/summary",
            locals: { booking: nil, quote: nil, message: message, errors: [] }
          )
        ]
      end
    end

    def summary_locals_for(form)
      {
        booking: form.booking,
        quote: form.quote,
        message: form.message,
        errors: form.errors
      }
    end

    def dates_refresh_message
      return @availability.errors.first if @availability.errors.any?
      return "Choose your check-in and check-out dates." unless @availability.dates_chosen?
      return "#{@lodge.name} is not taking bookings for those dates." unless @availability.any_offer?

      "No rooms or beds are available for those dates. Try another date range."
    end

    def booking_params
      @booking_params ||= params.permit(
        :start_date, :end_date, :booking_kind, :contact_name,
        :contact_email, :contact_phone, :accommodation_type_id,
        :member_work_party_code, :special_notes, :quoted_total,
        :booking_nonce, :room_id, bed_counts: {}, per_bunk_codes: {}
      )
    end

    def defaults_for(form_params)
      defaults = {}
      kind = form_params[:booking_kind].presence

      if kind.blank?
        kind = default_kind
        defaults[:booking_kind] = kind if kind.present?
      end

      if kind == "bed" && form_params[:bed_counts].blank?
        bed_kind = @availability.default_bed_kind
        defaults[:bed_counts] = { bed_kind => "1" } if bed_kind.present?
      end

      if kind == "room" && form_params[:room_id].blank?
        room = @availability.rooms.find { |row| row[:free] != false } || @availability.rooms.first
        defaults[:room_id] = room[:room].id if room
      end

      defaults
    end

    def default_kind
      return "bed" if @availability.bed_offered? && @availability.default_bed_kind.present?
      if @availability.room_offered? && @availability.rooms.any?
        return "room"
      end
      return "lodge" if @availability.whole_lodge_offered? && @availability.whole_lodge_available?

      nil
    end
  end
end
