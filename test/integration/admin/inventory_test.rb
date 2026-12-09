require "test_helper"

class Admin::InventoryTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_admin
  end

  test "a lodge can be created and updated" do
    post admin_lodges_path, params: { lodge: { name: "New Lodge", city: "Taupo", active: "1" } }
    lodge = Lodge.find_by!(name: "New Lodge")
    assert_redirected_to admin_lodges_path

    patch admin_lodge_path(lodge), params: { lodge: { name: "Renamed Lodge", active: "0" } }

    assert_redirected_to admin_lodges_path
    assert_equal "Renamed Lodge", lodge.reload.name
    assert_not lodge.active?
  end

  test "a lodge with beds cannot be deleted" do
    lodge = build_lodge
    build_bed(lodge: lodge)

    delete admin_lodge_path(lodge)

    assert_redirected_to admin_lodges_path
    assert Lodge.exists?(lodge.id)
  end

  test "a bed can be created and updated" do
    lodge = build_lodge

    post admin_beds_path, params: { bed: { lodge_id: lodge.id, kind: "double", label: "Double 1", capacity: 2, active: "1" } }
    bed = lodge.beds.find_by!(label: "Double 1")
    assert_redirected_to admin_beds_path(lodge_id: lodge.id)

    patch admin_bed_path(bed), params: { bed: { capacity: 3, active: "0" } }

    assert_redirected_to admin_beds_path(lodge_id: lodge.id)
    assert_equal 3, bed.reload.capacity
    assert_not bed.active?
  end

  test "a bed with assignments cannot be deleted" do
    lodge = build_bookable_lodge
    bed = build_bed(lodge: lodge)
    booking = build_submitted_booking(lodge: lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: booking.start_date)

    delete admin_bed_path(bed)

    assert_redirected_to admin_beds_path(lodge_id: lodge.id)
    assert Bed.exists?(bed.id)
  end
end
