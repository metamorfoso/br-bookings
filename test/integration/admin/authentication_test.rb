require "test_helper"

class Admin::AuthenticationTest < ActionDispatch::IntegrationTest
  test "an unauthenticated visitor is sent to the login page" do
    get admin_root_path

    assert_redirected_to admin_login_path
  end

  test "a valid active admin can sign in and reach the dashboard" do
    admin = build_admin_user(password: "a very long password")

    post admin_login_path, params: { email: admin.email, password: "a very long password" }
    follow_redirect!

    assert_response :success
    assert_includes response.body, "Dashboard"
    assert_equal admin.id, session[:admin_user_id]
    assert admin.reload.last_login_at.present?
  end

  test "a wrong password is refused without revealing which field failed" do
    admin = build_admin_user(password: "a very long password")

    post admin_login_path, params: { email: admin.email, password: "wrong password" }

    assert_response :unprocessable_entity
    assert_nil session[:admin_user_id]
    assert_includes response.body, "do not match"
  end

  test "an inactive admin cannot sign in" do
    admin = build_admin_user(password: "a very long password", active: false)

    post admin_login_path, params: { email: admin.email, password: "a very long password" }

    assert_response :unprocessable_entity
    assert_nil session[:admin_user_id]
  end

  test "signing out clears the session" do
    sign_in_admin

    delete admin_logout_path

    assert_redirected_to admin_login_path
    assert_nil session[:admin_user_id]
  end

  test "a stale session is treated as signed out" do
    sign_in_admin

    travel_to(13.hours.from_now) do
      get admin_root_path
    end

    assert_redirected_to admin_login_path
  end
end
