module Public
  # The tokenless payment handoff, the fenced stub provider, and the payment
  # callback (architecture/10-payments-plan.md §9).
  #
  # The shape follows Stripe Checkout: `start` creates a session and redirects
  # to its `url`; the provider page is reachable from that URL alone; the
  # provider sends the browser to `success_url`; and fulfillment is keyed by
  # `client_reference_id`, never by the browser session. The raw booking token
  # stays in the session and is only used for the final confirmation redirect.
  class PaymentsController < BaseController
    before_action :set_token_page_headers
    before_action :set_pending_booking, only: :start
    before_action :set_checkout, only: %i[stub create return]

    rate_limit to: 10, within: 1.minute, only: :create

    # The tokenless handoff. Creates a checkout session and redirects to the
    # provider's hosted page. With Stripe this action calls
    # `Stripe::Checkout::Session.create` and redirects to `session.url`.
    def start
      if Payments.stub_enabled?
        redirect_to Payments::StubCheckout.create(@booking).url, status: :see_other
      else
        render :unavailable
      end
    end

    # The stub provider page. This is deliberately a separate endpoint and
    # view, never a production surface. It is reached by its session id, like
    # a hosted Checkout page, and never reads the booking token.
    def stub
      redirect_to @checkout.success_url, status: :see_other if @checkout.paid?
    end

    # The provider-side payment action. The stub captures synchronously; a
    # real integration would leave this to Stripe and fulfil from the
    # `checkout.session.completed` webhook. Either way the browser then goes
    # to `success_url`, not straight to the confirmation page.
    def create
      Payments::Capture.new(@checkout.booking, processor: Payments::StubProcessor.new).call

      redirect_to @checkout.success_url, status: :see_other
    rescue Payments::ServiceError => e
      @booking = @checkout.booking.reload
      @error = e.message
      render :stub, status: :unprocessable_entity
    end

    # The Stripe-style return route. The session id is looked up server-side;
    # the query string is never trusted for the booking or the amount. The
    # webhook is the authoritative fulfilment path, so this route only reads
    # the result and hands the browser the bearer link.
    def return
      unless @checkout.booking.confirmed?
        redirect_to stub_booking_payment_path(session_id: @checkout.id),
                    status: :see_other
        return
      end

      redirect_to booking_path(access_token_for(@checkout.booking)),
                  status: :see_other
    end

    private

    def set_checkout
      @checkout = Payments::StubCheckout.find(params[:session_id])
      head :not_found if @checkout.nil? || !Payments.stub_enabled?
    end

    # The browser normally still holds the token from the booking form. A
    # return in another browser has no session token, so issue a fresh one
    # rather than send the guest to a dead link.
    def access_token_for(booking)
      token = session[:booking_token]
      return token if token.present? && Booking.find_by_confirmation_token(token) == booking

      booking.rotate_confirmation_token!.tap { |raw| session[:booking_token] = raw }
    end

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
