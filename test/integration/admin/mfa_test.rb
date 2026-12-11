require "test_helper"

class Admin::MfaTest < ActionDispatch::IntegrationTest
  PASSWORD = "a very long password"

  setup do
    @previous_flag = Rails.configuration.x.admin_mfa_enabled
    Rails.configuration.x.admin_mfa_enabled = true
  end

  teardown do
    Rails.configuration.x.admin_mfa_enabled = @previous_flag
  end

  test "sign-in needs only the password while the flag is off" do
    Rails.configuration.x.admin_mfa_enabled = false
    admin = build_admin_user(password: PASSWORD)
    admin.start_mfa_enrollment!
    admin.enable_mfa!

    post admin_login_path, params: { email: admin.email, password: PASSWORD }

    assert_redirected_to admin_root_path
    assert_equal admin.id, session[:admin_user_id]
    assert_nil session[:admin_mfa_user_id]
  end

  test "an enrolled admin is sent to the code step before the session is live" do
    admin, = enroll(build_admin_user(password: PASSWORD))

    post admin_login_path, params: { email: admin.email, password: PASSWORD }

    assert_redirected_to admin_mfa_path
    assert_nil session[:admin_user_id]
    assert_equal admin.id, session[:admin_mfa_user_id]

    get admin_root_path
    assert_redirected_to admin_login_path
  end

  test "a valid code opens the session" do
    admin, = enroll(build_admin_user(password: PASSWORD))

    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: current_code(admin) }

    assert_redirected_to admin_root_path
    assert_equal admin.id, session[:admin_user_id]
    assert_nil session[:admin_mfa_user_id]
    assert admin.reload.last_login_at.present?
  end

  test "a wrong code is refused without opening the session" do
    admin, = enroll(build_admin_user(password: PASSWORD))

    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: "000000" }

    assert_response :unprocessable_entity
    assert_nil session[:admin_user_id]
    assert_includes response.body, "not valid"
  end

  test "a code cannot be replayed in its own interval" do
    admin, = enroll(build_admin_user(password: PASSWORD))
    code = current_code(admin)

    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: code }
    assert_equal admin.id, session[:admin_user_id]

    delete admin_logout_path
    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: code }

    assert_response :unprocessable_entity
    assert_nil session[:admin_user_id]
  end

  test "a recovery code works once" do
    admin = build_admin_user(password: PASSWORD)
    codes = enroll(admin).last

    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: codes.first }

    assert_redirected_to admin_root_path
    assert_equal admin.id, session[:admin_user_id]
    assert_equal 9, admin.reload.otp_recovery_code_digests.size

    delete admin_logout_path
    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: codes.first }

    assert_response :unprocessable_entity
    assert_nil session[:admin_user_id]
  end

  test "an unenrolled admin is walked through setup and signs in afterwards" do
    admin = build_admin_user(password: PASSWORD)

    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    assert_redirected_to admin_mfa_path

    get admin_mfa_path
    assert_redirected_to admin_setup_mfa_path

    get admin_setup_mfa_path
    assert_response :success
    assert_includes response.body, "Set up two-factor authentication"
    assert_includes response.body, "<svg"

    post admin_enable_mfa_path, params: { code: current_code(admin.reload) }

    assert_redirected_to admin_recovery_codes_mfa_path
    assert_equal admin.id, session[:admin_user_id]
    codes = session[:admin_mfa_recovery_codes]
    assert_equal Admin::Mfa::RECOVERY_CODE_COUNT, codes.size

    get admin_recovery_codes_mfa_path
    assert_response :success
    assert_includes response.body, codes.first
    assert_nil session[:admin_mfa_recovery_codes]
  end

  test "the pending window expires" do
    admin, = enroll(build_admin_user(password: PASSWORD))

    post admin_login_path, params: { email: admin.email, password: PASSWORD }

    travel_to(Admin::Mfa::PENDING_TTL.from_now + 1.minute) do
      post admin_verify_mfa_path, params: { code: current_code(admin) }
    end

    assert_redirected_to admin_login_path
    assert_nil session[:admin_user_id]
    assert_nil session[:admin_mfa_user_id]
  end

  test "a signed-in admin can turn the factor off with their password" do
    admin = build_admin_user(password: PASSWORD)
    enroll(admin)

    sign_in_admin_through_mfa(admin)

    get admin_mfa_path
    assert_response :success
    assert_includes response.body, "is <strong>on</strong>"

    delete admin_disable_mfa_path, params: { password: "wrong password" }
    assert_redirected_to admin_mfa_path
    assert admin.reload.mfa_enrolled?

    delete admin_disable_mfa_path, params: { password: PASSWORD }
    assert_redirected_to admin_mfa_path
    assert_not admin.reload.mfa_enrolled?
  end

  test "a signed-in admin can enroll before the flag is turned on" do
    Rails.configuration.x.admin_mfa_enabled = false
    admin = build_admin_user(password: PASSWORD)
    sign_in_admin(admin)

    get admin_mfa_path
    assert_response :success
    assert_includes response.body, "is <strong>off</strong>"

    get admin_setup_mfa_path
    assert_response :success

    post admin_enable_mfa_path, params: { code: current_code(admin.reload) }
    assert_redirected_to admin_recovery_codes_mfa_path
    assert admin.reload.mfa_enrolled?
  end

  test "a session opened before the flag was turned on ends for an unenrolled admin" do
    Rails.configuration.x.admin_mfa_enabled = false
    admin = build_admin_user(password: PASSWORD)
    sign_in_admin(admin)
    assert_equal admin.id, session[:admin_user_id]

    Rails.configuration.x.admin_mfa_enabled = true

    get admin_root_path
    assert_redirected_to admin_login_path
  end

  private

  def enroll(admin)
    admin.start_mfa_enrollment!
    [ admin, admin.enable_mfa! ]
  end

  def current_code(admin)
    ROTP::TOTP.new(admin.otp_secret, issuer: Admin::Mfa::OTP_ISSUER).now
  end

  def sign_in_admin_through_mfa(admin)
    post admin_login_path, params: { email: admin.email, password: PASSWORD }
    post admin_verify_mfa_path, params: { code: current_code(admin) }
    assert_equal admin.id, session[:admin_user_id]
  end
end
