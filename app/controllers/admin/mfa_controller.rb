module Admin
  # The second factor: challenge for an enrolled admin, enrollment for one who
  # has not set it up yet, and the signed-in management page.
  #
  # Session shape, kept in three places only (SessionsController starts it,
  # this controller consumes it):
  #   admin_mfa_user_id / admin_mfa_expires_at -> a password has passed
  #   admin_mfa_recovery_codes                 -> one-time display after enabling
  class MfaController < BaseController
    skip_before_action :require_admin!, only: %i[show verify setup enable]
    before_action :require_admin!, only: %i[recovery_codes destroy]
    before_action :require_pending_or_signed_in!, only: %i[show verify setup enable]

    rate_limit to: 10, within: 1.minute, only: %i[verify enable]
    layout "admin"

    def show
      if current_admin
        @admin = current_admin
        render :status
      elsif pending_admin&.mfa_enrolled?
        @admin = pending_admin
        render :show
      else
        redirect_to admin_setup_mfa_path
      end
    end

    def verify
      admin = pending_admin

      unless admin
        redirect_to admin_login_path,
                    alert: "Your sign-in window expired. Enter your password again."
        return
      end

      return redirect_to admin_setup_mfa_path unless admin.mfa_enrolled?

      if admin.verify_totp(params[:code].to_s) ||
         admin.verify_recovery_code(params[:code].to_s)
        complete_login(admin)
        redirect_to admin_return_path, notice: "Signed in."
      else
        flash.now[:alert] = "That code is not valid. Try again or use a recovery code."
        @admin = admin
        render :show, status: :unprocessable_entity
      end
    end

    def setup
      @admin = current_admin || pending_admin

      if @admin.mfa_enrolled?
        redirect_to admin_mfa_path, notice: "Two-factor authentication is already on."
        return
      end

      @admin.start_mfa_enrollment!
      render_setup
    end

    def enable
      @admin = current_admin || pending_admin

      if @admin.otp_secret.blank?
        redirect_to admin_setup_mfa_path, alert: "Start the setup again."
        return
      end

      unless @admin.valid_totp?(params[:code].to_s)
        flash.now[:alert] = "That code is not valid. Enter the current code from the app."
        render_setup(status: :unprocessable_entity)
        return
      end

      was_signed_in = current_admin.present?
      recovery_codes = @admin.enable_mfa!
      complete_login(@admin) unless was_signed_in
      session[:admin_mfa_recovery_codes] = recovery_codes

      redirect_to admin_recovery_codes_mfa_path
    end

    def recovery_codes
      @codes = Array(session.delete(:admin_mfa_recovery_codes))

      return unless @codes.empty?

      redirect_to admin_mfa_path, notice: "Recovery codes are only shown once, right after setup."
    end

    def destroy
      admin = current_admin

      unless admin.authenticate(params[:password].to_s)
        redirect_to admin_mfa_path, alert: "That password does not match."
        return
      end

      admin.disable_mfa!
      redirect_to admin_mfa_path, notice: "Two-factor authentication is off."
    end

    private

    def require_pending_or_signed_in!
      return if current_admin || pending_admin

      redirect_to admin_login_path, alert: "Sign in to continue."
    end

    def pending_admin
      return @pending_admin if defined?(@pending_admin)

      id = session[:admin_mfa_user_id]
      expires_at = session[:admin_mfa_expires_at].to_i

      @pending_admin = if id.present? && expires_at > Time.current.to_i
        AdminUser.find_by(id: id, active: true)
      end

      clear_pending! unless @pending_admin
      @pending_admin
    end

    def clear_pending!
      session.delete(:admin_mfa_user_id)
      session.delete(:admin_mfa_expires_at)
    end

    def render_setup(status: :ok)
      @provisioning_uri = @admin.provisioning_uri
      @qr_svg = RQRCode::QRCode.new(@provisioning_uri).as_svg(
        module_size: 5,
        standalone: true,
        shape_rendering: "crispEdges",
        color: "111111",
        fill: "ffffff",
        viewbox: true
      )
      render :setup, status: status
    end
  end
end
