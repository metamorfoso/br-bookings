require "test_helper"

class Admin::ClosureRequestsTest < ActionDispatch::IntegrationTest
  setup do
    @lodge = build_bookable_lodge
    2.times { |i| build_bed(lodge: @lodge, kind: "bunk", label: "Bunk #{i + 1}") }
    build_bed(lodge: @lodge, kind: "double", label: "Double")
    sign_in_admin
    @first = Time.zone.today + 5
    @last = @first + 1
  end

  test "the index lists closure batches" do
    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "whole_lodge",
                   first_night: @first, last_night: @last,
                   reason: "maintenance", notes: "Roof" }

    get admin_closures_path

    assert_response :success
    assert_includes response.body, @lodge.name
    assert_includes response.body, "Roof"
  end

  test "blocking the whole lodge creates one row per night" do
    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "whole_lodge",
                   first_night: @first, last_night: @last,
                   reason: "closed_season", notes: "Winter" }

    assert_redirected_to admin_closures_path(lodge_id: @lodge.id)
    assert_equal 2, LodgeClosure.where(lodge_id: @lodge.id, bed_id: nil).count
  end

  test "blocking beds of one kind creates a batch" do
    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "beds", bed_kind: "bunk", count: 2,
                   first_night: @first, last_night: @last,
                   reason: "maintenance", notes: "Bunks" }

    rows = LodgeClosure.where(lodge_id: @lodge.id)
    assert_equal 4, rows.count
    assert_equal 2, rows.distinct.count(:bed_id)
    assert rows.all? { |row| row.bed.kind == "bunk" }
  end

  test "a conflict renders the form and writes nothing" do
    booking = build_submitted_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: @lodge.beds.first, night_date: @first)

    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "whole_lodge",
                   first_night: @first, last_night: @last,
                   reason: "maintenance" }

    assert_response :unprocessable_entity
    assert_equal 0, LodgeClosure.where(lodge_id: @lodge.id).count
  end

  test "a batch can be reopened" do
    post admin_closures_path,
         params: { lodge_id: @lodge.id, scope: "whole_lodge",
                   first_night: @first, last_night: @last, reason: "maintenance" }
    batch = LodgeClosure.where(lodge_id: @lodge.id).first.closure_batch_id

    delete admin_closure_path(batch)

    assert_redirected_to admin_closures_path
    assert_equal 0, LodgeClosure.where(lodge_id: @lodge.id).count
  end
end
