require "test_helper"

class AdminUserPasswordTest < ActiveSupport::TestCase
  test "a password shorter than 12 characters is refused" do
    admin = AdminUser.new(email: "short@example.com", name: "Short",
                          password: "short", password_confirmation: "short")

    assert_not admin.valid?
    assert_includes admin.errors[:password], "is too short (minimum is 12 characters)"
  end

  test "a 12 character password is accepted" do
    admin = build_admin_user(password: "twelve chars")

    assert admin.persisted?
  end
end
