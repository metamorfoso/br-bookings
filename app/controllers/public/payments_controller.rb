module Public
  # The tokenless payment review, the fenced stub provider, and the payment
  # callback (architecture/10-payments-plan.md §9).
  #
  # The review screen reads the token from the session; the stub posts it in
  # the body. The raw token therefore never appears in the review URL, and
  # the success redirect is the only token-bearing Location.
  class PaymentsController < BaseController
    before_action :set_token_page_headers
    before_action :set_pending_booking, only: %i[new stub]

    rate_limit to: 10, within: 1.minute, only: :create

    # The real payment review. With a hosted provider this action creates a
    # checkout and redirects away; the stub link below is the local stand-in.
    def new
      @stub_enabled = Payments.stub_enabled?
    end

    # The stub provider page. This is deliberately a separate endpoint and
    # view, never a production surface. It stands in for the hosted provider
    # page and returns through the same callback as a real checkout would.
    def stub
      head :not_found unless Payments.stub_enabled?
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
      render :stub, status: :unprocessable_entity
    end

    # Future provider callback. The real return route belongs to the Stripe
    # slice; until then it is indistinguishable from an unknown path.
    def return
      head :not_found
    end

    private

    def set_pending_booking
      token = session[:booking_token]
      return redirect_to root_path, status: :see_other if token.blank?

      @booking = Booking.find_by_confirmation_token(token)
      return redirect_to root_path, status: :see_other if @booking.nil?

      case @booking.status
      when "pending_payment"
        nil
      when "confirmed", "pending_admin_approval", "abandoned", "cancelled"
        redirect_to booking_path(token), status: :see_other
      else
        redirect_to root_path, status: :see_other
      end
    end
  end
end
