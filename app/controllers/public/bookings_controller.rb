module Public
  # The quote, submit, confirmation, access and cancellation endpoints
  # (architecture/09-public-booking-flow-plan.md §4, §7.5).
  #
  # The controller composes services; it never allocates beds, prices a stay
  # or writes request rows itself.
  class BookingsController < BaseController
    VISIBLE_STATUSES = %w[pending_payment pending_admin_approval confirmed cancelled abandoned].freeze

    before_action :set_no_cache_headers, only: %i[review create]
    before_action :set_token_page_headers, only: %i[confirmation show cancel]
    before_action :set_lodge, only: %i[review create]

    rate_limit to: 60, within: 1.minute, only: :review
    rate_limit to: 10, within: 1.minute, only: :create
    rate_limit to: 10, within: 1.minute, only: :cancel

    # Read-only quote. Always 200 for a Turbo Stream: an unavailable mix is
    # normal form state, not a server error (D3, §6.4).
    def review
      @form = build_form
      review = @form.review

      respond_to do |format|
        format.turbo_stream { render_summary_stream }
        format.html do
          if review
            build_availability
            render :review
          else
            render_availability
          end
        end
      end
    end

    # The only write path: create the draft, then submit it with the final
    # price guard.
    def create
      if consumed_nonce?
        redirect_to bookings_confirmation_path, status: :see_other
        return
      end

      @form = build_form
      result = @form.submit

      if result
        session.delete(:booking_nonce)
        session[:booking_token] = result.raw_token
        redirect_to bookings_confirmation_path, status: :see_other, notice: "Your beds are held."
      else
        respond_to do |format|
          format.turbo_stream { render_summary_stream(with_availability: true) }
          format.html { render_availability }
        end
      end
    end

    # Tokenless confirmation. The raw token is held in the session and only
    # ever appears in the link shown on this page (D7).
    def confirmation
      @booking = visible_booking(Booking.find_by_confirmation_token(session[:booking_token]))

      if @booking.nil?
        redirect_to root_path, status: :see_other, alert: "Open the booking link to view a booking."
      end
    end

    # The bearer-credential access page (D8). A draft or completed booking
    # is not reachable through the token flow and is treated as unknown.
    def show
      @booking = find_booking_by_token!(params[:token])
      session[:booking_token] = params[:token]
      load_cancellation_preview
    end

    # Self-service cancellation with the token in the body, never the path.
    def cancel
      @booking = find_booking_by_token!(params[:token])

      BookingCanceller.new(
        @booking,
        actor: :self_service,
        reason: params[:reason],
        explanation: params[:explanation],
        expected_refund_amount: params[:expected_refund_amount]
      ).call

      session[:booking_token] = params[:token]
      redirect_to bookings_confirmation_path, status: :see_other, notice: "Your booking has been cancelled."
    rescue CancellationServiceError, ActiveRecord::RecordInvalid => e
      @booking.reload
      load_cancellation_preview
      @cancellation_error = e.message
      render :show, status: :unprocessable_entity
    end

    private

    def set_lodge
      @lodge = Lodge.where(active: true).find(params[:lodge_id])
    end

    def booking_params
      @booking_params ||= params.permit(
        :lodge_id, :start_date, :end_date, :booking_kind, :party_size,
        :contact_name, :contact_email, :contact_phone, :accommodation_type_id,
        :member_work_party_credits, :special_notes, :quoted_total,
        :booking_nonce, bed_counts: {}
      )
    end

    def build_form
      BookingForm.new(lodge: @lodge, member_verified: member_verified?, params: booking_params.to_h)
    end

    def build_availability
      @availability = LodgeAvailability.new(
        lodge: @lodge,
        start_date: booking_params[:start_date],
        end_date: booking_params[:end_date]
      )
    end

    # A nonce that the session no longer holds has already produced a
    # booking; replaying it redirects to confirmation instead of holding two
    # sets of beds (D13).
    def consumed_nonce?
      booking_params[:booking_nonce].present? && session[:booking_nonce].blank?
    end

    def render_summary_stream(with_availability: false)
      streams = [
        turbo_stream.replace(
          "booking-summary",
          partial: "public/bookings/summary",
          locals: summary_locals
        )
      ]

      if with_availability
        build_availability
        if @availability.valid?
          streams << turbo_stream.replace(
            "availability-summary",
            partial: "public/bookings/availability",
            locals: { availability: @availability }
          )
        end
      end

      render turbo_stream: streams
    end

    def summary_locals
      {
        form: @form,
        booking: @form.booking,
        quote: @form.quote,
        message: @form.message,
        errors: @form.errors
      }
    end

    def render_availability
      build_availability
      @form_available = @form && @form.booking.present?
      render "public/lodges/availability", status: :unprocessable_entity
    end

    def find_booking_by_token!(raw)
      booking = visible_booking(Booking.find_by_confirmation_token(raw))
      raise ActiveRecord::RecordNotFound if booking.nil?

      booking
    end

    def visible_booking(booking)
      booking if booking && VISIBLE_STATUSES.include?(booking.status)
    end

    def load_cancellation_preview
      @preview = Cancellation::Preview.new(@booking).call
      @cancellation_error = nil
    rescue CancellationServiceError => e
      @preview = nil
      @cancellation_error = e.message
    end
  end
end
