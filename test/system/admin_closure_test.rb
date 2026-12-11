require "application_system_test_case"

# Creating a closure takes the lodge advisory lock outside an outer
# transaction. This browser journey covers the admin form and the writer.
class AdminClosureTest < ApplicationSystemTestCase
  # The closure writer takes a transaction-scoped advisory lock. A
  # transactional fixture would supply the transaction and hide the bug this
  # test targets.
  self.use_transactional_tests = false

  FIRST_NIGHT = Time.zone.today + 20
  LAST_NIGHT = FIRST_NIGHT + 1

  setup do
    @admin = build_admin_user(email: "closure-#{SecureRandom.hex(4)}@example.com")
    @lodge = build_bookable_lodge(name: "Closure Lodge #{SecureRandom.hex(4)}")
    build_bed(lodge: @lodge, kind: "bunk")
  end

  teardown do
    next if @lodge.nil?

    LodgeClosure.where(lodge_id: @lodge.id).delete_all
    @lodge.destroy!
    @admin&.destroy!
  end

  test "an admin blocks the whole lodge for a range" do
    sign_in_admin_in_browser

    visit new_admin_closure_path(lodge_id: @lodge.id, scope: "whole_lodge")

    assert_text "Block dates"
    fill_in "First night", with: FIRST_NIGHT.iso8601
    fill_in "Last night (inclusive)", with: LAST_NIGHT.iso8601
    fill_in "Notes", with: "E2E maintenance"
    click_button "Block dates"

    assert_text "Blocked 2 nights"
    closures = LodgeClosure.where(lodge_id: @lodge.id)
    assert_equal 2, closures.count
    assert closures.all?(&:whole_lodge?)
    assert_equal "E2E maintenance", closures.first.notes
  end

  private

  def sign_in_admin_in_browser
    visit admin_login_path
    fill_in "Email", with: @admin.email
    fill_in "Password", with: @admin.password
    click_button "Sign in"
    assert_text "Dashboard"
  end
end
