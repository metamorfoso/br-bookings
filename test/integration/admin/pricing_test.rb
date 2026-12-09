require "test_helper"

class Admin::PricingTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_admin
  end

  test "a policy can be created for a lodge" do
    lodge = build_lodge

    post admin_policies_path,
         params: { policy: { target_id: lodge.id, allows_bed_target: "1",
                             valid_from: Time.zone.today, active: "1" } }

    assert_redirected_to admin_policies_path
    policy = lodge.policy
    assert policy.allows_bed_target?
    assert_not policy.allows_whole_target?
  end

  test "updating a policy keeps whole lodge off" do
    lodge = build_bookable_lodge
    policy = lodge.policy
    policy.update_column(:allows_whole_target, true)

    patch admin_policy_path(policy),
          params: { policy: { target_id: lodge.id, allows_bed_target: "1",
                              allows_whole_target: "1", valid_from: Time.zone.today, active: "1" } }

    assert_redirected_to admin_policies_path
    assert_not policy.reload.allows_whole_target?
  end

  test "a rate table stores the four cells" do
    lodge = build_lodge

    post admin_pricing_tables_path,
         params: {
           pricing_table: {
             name: "Summer rates",
             scope: "lodge:#{lodge.id}",
             valid_from: Time.zone.today,
             active: "1",
             bed_weekday: "70",
             bed_saturday: "80",
             lodge_weekday: "600",
             lodge_saturday: "700"
           }
         }

    assert_redirected_to admin_pricing_tables_path
    table = PricingTable.find_by!(name: "Summer rates")
    assert_equal "70", table.rate_for("bed", "weekday")
    assert_equal "700", table.rate_for("lodge", "saturday")
    assert_equal "lodge", table.scope_kind
    assert_equal lodge.id, table.scope_id
  end

  test "the price checker quotes a sample stay" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)

    get admin_price_checker_path,
        params: { lodge_id: lodge.id, start_date: Time.zone.today + 7,
                  end_date: Time.zone.today + 9, bed_count: 2 }

    assert_response :success
    assert_includes response.body, "Base price"
    assert_includes response.body, "Total"
  end

  test "the price checker applies a work-party credit claim" do
    lodge = build_bookable_lodge
    build_pricing_table(lodge: lodge)

    get admin_price_checker_path,
        params: { lodge_id: lodge.id, start_date: Time.zone.today + 7,
                  end_date: Time.zone.today + 9, bed_count: 1,
                  member: "1", credits: 6 }

    assert_response :success
    assert_includes response.body, "6 days work party"
  end

  test "the price checker reports a lodge with no rate table" do
    lodge = build_bookable_lodge

    get admin_price_checker_path,
        params: { lodge_id: lodge.id, start_date: Time.zone.today + 7,
                  end_date: Time.zone.today + 9, bed_count: 1 }

    assert_response :success
    assert_match(/not taking bookings|could not|rate/i, response.body)
  end
end
