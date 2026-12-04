module Public
  # The tokenless payment screen and its stub callback
  # (architecture/10-payments-plan.md §9).
  #
  # The screen reads the token from the session; the form posts it in the
  # body. The raw token therefore never appears in the payment URL, and the
  # success redirect is the only token-bearing Location.
  class PaymentsController < BaseController
    before_action :set_token_page_headers

    rate_limit to: 10, within: 1.minute, only: :create

    # Shows the payment screen for the booking held in the session.
    def new
      token = session[:booking_token]
      return redirect_to root_path, status: :see_other if token.blank?

      @booking = Booking.find_by_confirmation_token(token)
      return redirect_to root_path, status: :see_other if @booking.nil?

      case @booking.status
      when "pending_payment"
        @stub_enabled = Payments.stub_enabled?
        render :new
      when "confirmed", "pending_admin_approval", "abandoned", "cancelled"
        redirect_to booking_path(token), status: :see_other
      else
        redirect_to root_path, status: :see_other
      end
    end

    # The stub callback. The token is in the body, never in a Location on
    # failure; a successful payment is the one redirect that carries it.
    def create
      booking = Booking.find_by_confirmation_token(params[:token])
      return head :not_found if booking.nil? || !Payments.stub_enabled?

      Payments::Capture.new(booking, processor: Payments::StubProcessor.new).call

      session[:booking_token] = params[:token]
      redirect_to booking_path(params[:token]), status: :see_other,
                  notice: "Payment received. Your booking is confirmed."
    rescue Payments::ServiceError => e
      @booking = booking.reload
      @stub_enabled = Payments.stub_enabled?
      @error = e.message
      render :new, status: :unprocessable_entity
    end

    # Future provider callback. The real return route belongs to the Stripe
    # slice; until then it is indistinguishable from an unknown path.
    def return
      head :not_found
    end
  end
end
