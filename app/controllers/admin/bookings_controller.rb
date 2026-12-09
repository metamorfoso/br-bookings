module Admin
  class BookingsController < BaseController
    layout "admin"

    before_action :set_booking, only: %i[
      show cancel_form cancel record_payment mark_unpaid resend_link
      edit_contact update_contact complete
    ]

    def index
      search = Admin::BookingSearch.new(params)
      relation = search.call

      @scope = search.scope
      @search = search
      @total = relation.count
      @bookings = relation.limit(search.per_page).offset((search.page - 1) * search.per_page)
      @lodges = Lodge.order(:name)
    end

    def show
      @events = @booking.booking_events.ordered
      @line_items = @booking.line_items.ordered
      @payments = @booking.payments.order(:created_at)
      @attempts = @booking.checkout_attempts.order(:created_at)
      @cancellation = @booking.booking_cancellation
      @bed_requests = @booking.bed_requests.order(:bed_kind)
      @credit_claims = @booking.credit_claims.order(:created_at)
      @assignments = @booking.bed_assignments.includes(:bed).order(:night_date, :bed_id)
      @pricing_snapshot = read_snapshot { @booking.pricing_snapshot! if @booking.priced? }
      @discount_snapshot = read_snapshot { @booking.discount_snapshot! if @booking.priced? }
    end

    def cancel_form
      @preview = Cancellation::Preview.new(@booking).call
    rescue CancellationServiceError => e
      redirect_to admin_booking_path(@booking), alert: e.message
    end

    def cancel
      BookingCanceller.new(
        @booking,
        actor: current_admin,
        reason: params[:reason],
        explanation: params[:explanation],
        actual_refund_pct: params[:actual_refund_pct].presence,
        override_reason: params[:override_reason],
        expected_refund_amount: params[:expected_refund_amount].presence
      ).call

      redirect_to admin_booking_path(@booking), notice: "Booking cancelled."
    rescue CancellationServiceError, ActiveRecord::RecordInvalid => e
      @booking.reload
      @preview = safe_preview
      @cancellation_error = e.message
      flash.now[:alert] = e.message
      render :cancel_form, status: :unprocessable_entity
    end

    def record_payment
      Payments::RecordManualPayment.new(
        @booking,
        admin: current_admin,
        amount: params[:amount],
        received_on: params[:received_on],
        bank_reference: params[:bank_reference]
      ).call

      redirect_to admin_booking_path(@booking), notice: "Payment recorded and booking confirmed."
    rescue Payments::ServiceError => e
      redirect_to admin_booking_path(@booking), alert: e.message
    end

    def mark_unpaid
      Admin::FailPayment.new(
        @booking,
        admin: current_admin,
        reason: params[:reason],
        notes: params[:notes]
      ).call

      redirect_to admin_booking_path(@booking), notice: "Beds released and booking abandoned."
    rescue Admin::BookingStateError => e
      redirect_to admin_booking_path(@booking), alert: e.message
    end

    def resend_link
      raw = Admin::RotateAccessLink.new(@booking, admin: current_admin).call
      url = "#{request.base_url}#{booking_path(raw)}"
      redirect_to admin_booking_path(@booking),
                  notice: "New access link (shown once): #{url}"
    rescue Admin::BookingStateError => e
      redirect_to admin_booking_path(@booking), alert: e.message
    end

    def edit_contact
    end

    def update_contact
      Admin::UpdateBookingDetails.new(
        @booking,
        admin: current_admin,
        attributes: contact_params
      ).call

      redirect_to admin_booking_path(@booking), notice: "Contact details updated."
    rescue Admin::BookingStateError, ActiveRecord::RecordInvalid => e
      @contact_error = e.message
      flash.now[:alert] = e.message
      render :edit_contact, status: :unprocessable_entity
    end

    def complete
      Admin::CompleteBooking.new(@booking, admin: current_admin).call
      redirect_to admin_booking_path(@booking), notice: "Booking completed."
    rescue Admin::BookingStateError => e
      redirect_to admin_booking_path(@booking), alert: e.message
    end

    private

    def set_booking
      @booking = Booking.includes(:lodge, :accommodation_type).find(params[:id])
    end

    def safe_preview
      Cancellation::Preview.new(@booking).call
    rescue CancellationServiceError
      nil
    end

    def contact_params
      params.permit(:contact_name, :contact_email, :contact_phone, :special_notes)
    end

    def read_snapshot
      yield
    rescue Snapshots::Snapshot::ShapeError => e
      Rails.logger.warn("admin_snapshot_read_failed #{e.message}")
      nil
    end
  end
end
