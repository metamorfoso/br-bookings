module Public
  # One shared member credential plus a session flag (D9). There are no
  # member accounts, so this is deliberately the whole of member access.
  class MemberSessionsController < BaseController
    rate_limit to: 5, within: 1.minute, only: :create

    def create
      if credential_valid?
        session[:member_verified_at] = Time.current.to_i
        redirect_to return_path
      else
        redirect_to return_path, alert: "That credential is not correct."
      end
    end

    def destroy
      session.delete(:member_verified_at)
      redirect_to return_path
    end

    private

    # Availability and token pages send `Referrer-Policy: no-referrer`, so
    # the browser submits the layout's member forms with `Origin: null`.
    # Origin comparison is impossible in that case, but the CSRF token is
    # still checked by `verified_request?`; only the origin check is skipped.
    def valid_request_origin?
      return true if request.origin == "null"

      super
    end

    # The token pages send no referrer, so `redirect_back` cannot rely on
    # `Referer`. The form carries the local path instead; anything else
    # falls back to the lodge list.
    def return_path
      path = params[:return_to].to_s
      return root_path unless path.start_with?("/") && !path.start_with?("//")

      path
    end

    def credential_valid?
      expected = ENV["MEMBER_BOOKING_CREDENTIAL"]
      return false if expected.blank?

      provided = params[:credential].to_s
      ActiveSupport::SecurityUtils.secure_compare(digest(provided), digest(expected))
    end

    def digest(value)
      Digest::SHA256.hexdigest(value)
    end
  end
end
