module Public
  # Shared behaviour for the public booking surface
  # (architecture/09-public-booking-flow-plan.md §7.5).
  #
  # Member access is a single shared credential plus a session flag, not an
  # account (D9). Token pages are uncached and send no referrer (D12).
  class BaseController < ApplicationController
    MEMBER_SESSION_TTL = 12.hours

    helper_method :member_verified?, :member_session_available?

    rescue_from ActiveRecord::RecordNotFound, with: :not_found

    private

    # One error surface for every missing page. The message is deliberately
    # generic: a token page must never reveal whether a booking exists.
    def not_found(_exception = nil)
      render_error_page
    end

    def render_error_page(title: "Page not found",
                          message: "That page is not available. The link may be " \
                                   "wrong, or it may have expired.",
                          back_path: root_path,
                          back_label: "Back to lodges")
      render "public/shared/error",
             status: :not_found,
             locals: {
               title: title,
               message: message,
               back_path: back_path,
               back_label: back_label
             }
    end

    # Member mode is available only when the shared credential is
    # configured. A blank env var fails closed.
    def member_session_available?
      ENV["MEMBER_BOOKING_CREDENTIAL"].present?
    end

    # True while the session flag is present and younger than 12 hours.
    def member_verified?
      verified_at = session[:member_verified_at]
      return false if verified_at.blank?

      Time.current.to_i - verified_at.to_i <= MEMBER_SESSION_TTL.to_i
    end

    # Bearer-token surfaces must never be stored or leak a referrer
    # (03-stack.md §6.1–§6.5).
    def set_token_page_headers
      response.set_header("Cache-Control", "no-store")
      response.set_header("Referrer-Policy", "no-referrer")
    end

    # The availability page shows guest/member state and a live quote, so a
    # cached copy is not useful.
    def set_no_cache_headers
      response.set_header("Cache-Control", "no-cache")
      response.set_header("Referrer-Policy", "no-referrer")
    end
  end
end
