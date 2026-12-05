module Public
  # The tokenless payment handoff and the confirmation page
  # (architecture/12-payment-confirmation-states.md §5.7, §6, §10).
  #
  # The browser return and the provider webhook are independent asynchronous
  # paths. The return page reconciles the session once, renders a temporary
  # state if capture has not happened, and polls a local status endpoint. The
  # status endpoint never calls the provider.
  class PaymentsController < BaseController
    LOCAL_OUTCOMES = %w[paid async_succeeded async_failed amount_mismatch].freeze

    before_action :set_token_page_headers
    before_action :set_noindex
    before_action :set_pending_booking, only: :start
    before_action :set_attempt, only: %i[stub create return status]
    before_action :require_local_checkout, only: %i[stub create]

    rate_limit to: 10, within: 1.minute, only: :create
    rate_limit to: 60, within: 1.minute, only: :status

    # The tokenless handoff. Creates a Checkout Session and redirects to the
    # provider's hosted page. A second visit reuses the live attempt while its
    # session is still open and unexpired.
    def start
      return render :unavailable unless Payments.configured?

      attempt = reusable_attempt

      if attempt.nil?
        return render_not_startable unless bookable_window?

        attempt = create_attempt!
      end

      return redirect_to(booking_payment_return_path(session_id: attempt.session_id), status: :see_other) if attempt.paid?

      redirect_to provider_url(attempt), status: :see_other, allow_other_host: true
    end

    # The local checkout page. Development and test only. It is reached by its
    # session id, like a hosted Checkout page, and never reads the booking
    # token.
    def stub
      @booking = @attempt.booking
      @checkout = Payments.provider.retrieve_session(session_id: @attempt.session_id)

      return render_payment_not_found if @checkout.nil?

      redirect_to booking_payment_return_path(session_id: @attempt.session_id), status: :see_other if @checkout.paid?
    end

    # The provider-side payment action. It records the payment and delivers a
    # signed event through the real webhook path; it never confirms the
    # booking synchronously.
    def create
      outcome = LOCAL_OUTCOMES.include?(params[:outcome]) ? params[:outcome].to_sym : :paid

      Payments.provider.complete_session(@attempt.session_id, outcome: outcome)

      redirect_to booking_payment_return_path(session_id: @attempt.session_id), status: :see_other
    rescue Payments::ProviderError => e
      @booking = @attempt.booking
      @checkout = Payments.provider.retrieve_session(session_id: @attempt.session_id)
      @error = e.message
      render :stub, status: :unprocessable_entity
    end

    # The provider return route. It reconciles once, unless local state already
    # settles the outcome, then projects the page from the database. It never
    # rotates or mints the confirmation token.
    def return
      retrieve_error = false

      begin
        reconcile_once!
      rescue Payments::ProviderError
        retrieve_error = true
      end

      @status = Payments::ReturnStatus.new(@attempt.reload, retrieve_error: retrieve_error)

      return render_payment_not_found if @status.state == :invalid

      if @status.state == :confirmed && token_belongs_to_booking?
        return redirect_to booking_path(session[:booking_token]), status: :see_other
      end

      render :return
    end

    # The poll endpoint. It reads the database only and returns the same
    # partial the return page renders.
    def status
      @status = Payments::ReturnStatus.new(@attempt)
      render partial: "public/payments/status",
             locals: { status: @status, show_reference: params[:view] != "access" }
    end

    private

    def set_noindex
      response.set_header("X-Robots-Tag", "noindex")
    end

    def set_attempt
      @attempt = CheckoutAttempt.find_by(session_id: params[:session_id])
      render_payment_not_found if @attempt.nil?
    end

    def require_local_checkout
      render_payment_not_found unless Payments.local_checkout?
    end

    def render_payment_not_found
      render_error_page(
        title: "Payment not found",
        message: "We could not find that payment. The link may have expired. " \
                 "Start again from the lodge page."
      )
    end

    def reusable_attempt
      attempt = CheckoutAttempt.live_for(@booking)
      return nil if attempt.nil?

      return attempt if attempt.paid?
      return attempt if attempt.provider_session_open? && !attempt.provider_expired?

      nil
    end

    def bookable_window?
      Payments.session_window_open?(@booking)
    end

    def render_not_startable
      @message = "This hold has expired. Start again to book these dates."
      render :unavailable
    end

    def create_attempt!
      snapshot = Payments.provider.create_session(booking: @booking)
      previous = CheckoutAttempt.live_for(@booking)
      attempt = nil

      CheckoutAttempt.transaction do
        previous&.update!(superseded_at: Time.current)
        attempt = @booking.checkout_attempts.create!(
          provider: provider_enum,
          session_id: snapshot.id,
          provider_url: snapshot.url,
          provider_status: snapshot.status.presence || "open",
          payment_status: snapshot.payment_status.presence || "unpaid",
          payment_intent_id: snapshot.payment_intent_id,
          provider_amount: snapshot.amount_total,
          provider_currency: snapshot.currency,
          provider_expires_at: snapshot.expires_at,
          outcome: :pending,
          application: :pending
        )
      end

      Payments::ExpireCheckoutSessionJob.perform_later(previous.id) if previous
      attempt
    end

    def provider_enum
      case Payments.provider
      when Payments::Providers::Stripe then :stripe
      when Payments::Providers::Fake then :fake
      else :stub
      end
    end

    def provider_url(attempt)
      attempt.provider_url.presence ||
        Payments.provider.retrieve_session(session_id: attempt.session_id)&.url
    end

    def reconcile_once!
      # A terminal attempt or a settled booking needs no provider call. A paid
      # attempt with `application = pending` is left for the queued
      # application job, so the page can show `capture_pending` until it runs
      # (architecture/12-payment-confirmation-states.md §13.3 row 1).
      return if skip_retrieve?

      Payments::ReconcileAttempt.new(@attempt).call
    end

    def skip_retrieve?
      @attempt.terminal? ||
        @attempt.booking.confirmed? ||
        @attempt.booking.completed? ||
        @attempt.booking.cancelled?
    end

    def token_belongs_to_booking?
      token = session[:booking_token]
      token.present? && Booking.find_by_confirmation_token(token)&.id == @attempt.booking_id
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
