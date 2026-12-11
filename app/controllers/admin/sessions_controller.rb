module Admin
  # Email and password sign-in for AdminUser. The session is a signed Rails
  # cookie; the 12-hour expiry is checked on every request by BaseController
  # (architecture/13 section 4.1).
  #
  # When ADMIN_MFA_ENABLED is on, a correct password only opens a short
  # pending window. The session is not authenticated until Admin::MfaController
  # accepts a TOTP or recovery code.
  class SessionsController < BaseController
    skip_before_action :require_admin!, only: %i[new create]

    rate_limit to: 5, within: 1.minute, only: :create
    layout "admin"

    def new
      return redirect_to admin_root_path if current_admin

      @admin = AdminUser.new
    end

    def create
      admin = AdminUser.find_by(email: params[:email].to_s.strip.downcase)

      if admin&.active? && admin.authenticate(params[:password].to_s)
        reset_session

        if Admin::Mfa.enabled?
          start_mfa(admin)
        else
          complete_login(admin)
          redirect_to admin_return_path, notice: "Signed in."
        end
      else
        @admin = AdminUser.new(email: params[:email].to_s.strip.downcase)
        flash.now[:alert] = "That email and password do not match an active admin."
        render :new, status: :unprocessable_entity
      end
    end

    def destroy
      reset_session
      redirect_to admin_login_path, notice: "Signed out."
    end

    private

    def start_mfa(admin)
      session[:admin_mfa_user_id] = admin.id
      session[:admin_mfa_expires_at] = Admin::Mfa::PENDING_TTL.from_now.to_i
      redirect_to admin_mfa_path
    end
  end
end
