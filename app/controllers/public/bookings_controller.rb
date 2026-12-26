module Public
  # The quote, submit, confirmation, access and cancellation endpoints
  # (architecture/09-public-booking-flow-plan.md §4, §7.5).
  #
  # The controller composes services; it never allocates beds, prices a stay
  # or writes request rows itself.
  class BookingsController < BaseController
    VISIBLE_STATUSES = %w[pending_payment pending_admin_approval confirmed cancelled abandoned].freeze

    before_action :set_no_cache_headers, only: %i[review create]
    before_action :set_token_page_headers, only: %i[show cancel_form cancel]
    before_action :set_lodge, only: %i[review create]

    rate_limit to: 60, within: 1.minute, only: :review
    rate_limit to: 10, within: 1.minute, only: :create
    rate_limit to: 10, within: 1.minute, only: %i[cancel_form cancel]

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
        redirect_to start_booking_payment_path, status: :see_other
        return
      end

      @form = build_form
      result = @form.submit

      if result
        session.delete(:booking_nonce)
        session[:booking_token] = result.raw_token

        if result.booking.pending_admin_approval?
          redirect_to booking_path(result.raw_token), status: :see_other,
                      notice: "Your request has been received."
        else
          redirect_to start_booking_payment_path, status: :see_other
        end
      else
        respond_to do |format|
          format.turbo_stream { render_summary_stream }
          format.html { render_availability }
        end
      end
    end

    # The bearer-credential access page (D8). A draft or completed booking
    # is not reachable through the token flow and is treated as unknown.
    def show
      @booking = find_booking_by_token!(params[:token])
      session[:booking_token] = params[:token]
      load_cancellation_preview
      load_payment_status
    end

    # The cancellation page. It is a sub-page of the access page so the
    # token stays on one bearer surface and the policy can be shown in full.
    def cancel_form
      @booking = find_booking_by_token!(params[:token])
      session[:booking_token] = params[:token]
      load_cancellation_preview

      if @preview.nil?
        return redirect_to booking_path(params[:token]), status: :see_other,
                   alert: @cancellation_error.presence || "This booking cannot be cancelled."
      end

      @terms = cancellation_terms
      render :cancel
    end

    # Self-service cancellation, scoped to the same token sub-path.
    def cancel
      @booking = find_booking_by_token!(params[:token])

      BookingCanceller.new(
        @booking,
        actor: :self_service,
        reason: "guest_requested",
        explanation: params[:explanation],
        expected_refund_amount: params[:expected_refund_amount]
      ).call

      session[:booking_token] = params[:token]
      redirect_to booking_path(params[:token]), status: :see_other,
                  notice: "Your booking has been cancelled."
    rescue CancellationServiceError, ActiveRecord::RecordInvalid => e
      @booking.reload
      load_cancellation_preview
      @terms = cancellation_terms
      @cancellation_error = e.message
      render :cancel, status: :unprocessable_entity
    end

    private

    def set_lodge
      @lodge = Lodge.where(active: true).find(params[:lodge_id])
    end

    def booking_params
      @booking_params ||= params.permit(
        :lodge_id, :start_date, :end_date, :booking_kind,
        :contact_name, :contact_email, :contact_phone, :accommodation_type_id,
        :member_work_party_code, :special_notes, :quoted_total,
        :booking_nonce, :room_id, bed_counts: {}, per_bunk_codes: {}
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

    def render_summary_stream
      render turbo_stream: [
        turbo_stream.replace(
          "booking-summary",
          partial: "public/bookings/summary",
          locals: summary_locals
        ),
        turbo_stream.replace(
          "booking-terms",
          partial: "public/bookings/cancellation_terms",
          locals: { terms: @form.cancellation_terms }
        )
      ]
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
      @form_available = @availability.bookable?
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

    # A booking in a state that cannot be cancelled has no cancellation form
    # and no preview to show. The status copy already says why, so a state
    # error here is not news to the booker. A deadline failure is: the
    # booking is still cancellable in principle but too late to cancel.
    def load_cancellation_preview
      @preview = Cancellation::Preview.new(@booking).call
      @cancellation_error = nil
    rescue CancellationNotAllowed
      @preview = nil
      @cancellation_error = nil
    rescue CancellationServiceError => e
      @preview = nil
      @cancellation_error = e.message
    end

    # The access page projects the same payment states as the return page.
    # The latest attempt is the one the guest is waiting on; a settled
    # booking never reaches this method.
    def cancellation_terms
      Cancellation::Terms.new(
        lodge: @booking.lodge,
        accommodation_type: @booking.accommodation_type,
        start_date: @booking.start_date
      ).call
    end

    def load_payment_status
      return unless @booking.pending_payment?

      @payment_attempt = CheckoutAttempt.live_for(@booking) ||
                         @booking.checkout_attempts.order(:created_at).last
      return if @payment_attempt.nil?

      @payment_status = Payments::ReturnStatus.new(@payment_attempt, booking: @booking)
    end
  end
end
