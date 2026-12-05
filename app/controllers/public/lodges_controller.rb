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

      if @availability.valid?
        # Reuse the nonce across date and bed changes so the hidden value in
        # the browser never goes stale. A successful submit deletes it.
        session[:booking_nonce] ||= SecureRandom.urlsafe_base64(16)

        @form_available = form_available?
        build_booking_form if @form_available
      end

      respond_to do |format|
        format.html
        format.turbo_stream { render_dates_refresh }
      end
    end

    private

    def build_booking_form
      form_params = defaults_for(booking_params.to_h).merge(booking_params.to_h)
      # The page defaulted a missing date range to today -> tomorrow; the
      # booking form must submit the same range, or its first quote sees
      # blank dates and refuses.
      form_params[:start_date] = @availability.start_date.iso8601 if form_params[:start_date].blank?
      form_params[:end_date] = @availability.end_date.iso8601 if form_params[:end_date].blank?
      @form = BookingForm.new(
        lodge: @lodge,
        member_verified: member_verified?,
        params: form_params
      )
      @form.review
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
            partial: "public/bookings/no_choice",
            locals: { message: message }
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
      return "#{@lodge.name} is not taking bookings for those dates." unless @availability.any_offer?

      "No beds are available for those dates. Try another date range."
    end

    def booking_params
      @booking_params ||= params.permit(
        :start_date, :end_date, :booking_kind, :contact_name,
        :contact_email, :contact_phone, :accommodation_type_id,
        :member_work_party_credits, :special_notes, :quoted_total,
        :booking_nonce, bed_counts: {}
      )
    end

    def form_available?
      return false unless @availability.any_offer?

      @availability.free_beds.any? || @availability.whole_lodge_available?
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

      defaults
    end

    def default_kind
      return "bed" if @availability.bed_offered? && @availability.default_bed_kind.present?
      return "lodge" if @availability.whole_lodge_offered? && @availability.whole_lodge_available?

      nil
    end
  end
end
