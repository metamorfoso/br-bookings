module Admin
  # Shared behaviour for the private admin surface (architecture/13
  # section 6). One AdminUser role in v1, a server-side session, and no
  # Devise.
  class BaseController < ApplicationController
    ADMIN_SESSION_TTL = 12.hours

    before_action :require_admin!
    before_action :set_admin_no_store_headers

    helper_method :current_admin

    private

    def current_admin
      return @current_admin if defined?(@current_admin)

      @current_admin = begin
        id = session[:admin_user_id]
        authenticated_at = session[:admin_authenticated_at]

        if id.present? && authenticated_at.present? &&
           Time.current.to_i - authenticated_at.to_i <= ADMIN_SESSION_TTL.to_i
          AdminUser.find_by(id: id, active: true)
        end
      end
    end

    def require_admin!
      return if current_admin

      session[:admin_return_to] = request.fullpath if request.request_method == "GET"
      redirect_to admin_login_path, alert: "Sign in to continue."
    end

    def set_admin_no_store_headers
      response.set_header("Cache-Control", "no-store")
    end
  end
end
