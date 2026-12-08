module Admin
  # Email and password sign-in for AdminUser. The session is a signed Rails
  # cookie; the 12-hour expiry is checked on every request by BaseController
  # (architecture/13 section 4.1).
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
        session[:admin_user_id] = admin.id
        session[:admin_authenticated_at] = Time.current.to_i
        admin.update_column(:last_login_at, Time.current)

        redirect_to admin_return_path, notice: "Signed in."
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

    def admin_return_path
      path = session.delete(:admin_return_to).to_s
      return admin_root_path unless path.start_with?("/") && !path.start_with?("//")

      path
    end
  end
end
