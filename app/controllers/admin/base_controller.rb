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
          admin = AdminUser.find_by(id: id, active: true)
          # Turning the flag on ends sessions of admins who have not enrolled,
          # so the next request walks them through setup instead of leaving a
          # 12-hour gap without the second factor.
          admin if admin && (!Admin::Mfa.enabled? || admin.mfa_enrolled?)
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

    # Where to send the admin after a successful sign-in (including the
    # second factor). Only local paths are honoured.
    def admin_return_path
      path = session.delete(:admin_return_to).to_s
      return admin_root_path unless path.start_with?("/") && !path.start_with?("//")

      path
    end

    # Called once the password (and second factor, when enabled) is satisfied.
    def complete_login(admin)
      return_to = session[:admin_return_to]
      reset_session
      session[:admin_return_to] = return_to if return_to.present?
      session[:admin_user_id] = admin.id
      session[:admin_authenticated_at] = Time.current.to_i
      admin.update_column(:last_login_at, Time.current)
    end
  end
end
