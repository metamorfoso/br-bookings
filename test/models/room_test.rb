require "test_helper"

class RoomTest < ActiveSupport::TestCase
  test "beds total counts the beds in the room" do
    room = build_room
    3.times { build_bed(room: room, kind: "bunk") }
    build_bed(room: room, kind: "double", capacity: 2)

    assert_equal 4, room.beds_total
  end

  test "people capacity sums the bed capacities" do
    room = build_room
    3.times { build_bed(room: room, kind: "bunk", capacity: 1) }
    build_bed(room: room, kind: "double", capacity: 2)

    assert_equal 5, room.people_capacity
  end

  test "a room of four bunks and one double has five beds and six places" do
    room = build_room
    4.times { build_bed(room: room, kind: "bunk", capacity: 1) }
    build_bed(room: room, kind: "double", capacity: 2)

    assert_equal 5, room.beds_total
    assert_equal 6, room.people_capacity
  end

  test "capacity is derived and never stored" do
    room = build_room

    assert_not room.has_attribute?(:capacity)
    assert_not room.has_attribute?(:beds_total)
    assert_not room.has_attribute?(:people_capacity)
  end

  test "an empty room has zero beds and zero capacity" do
    room = build_room

    assert_equal 0, room.beds_total
    assert_equal 0, room.people_capacity
  end

  test "a room belongs to a lodge and an accommodation type" do
    room = build_room

    assert_not_nil room.lodge
    assert_not_nil room.accommodation_type
  end
end

class LodgeTest < ActiveSupport::TestCase
  test "a lodge has rooms" do
    lodge = build_lodge
    build_room(lodge: lodge)

    assert_equal 1, lodge.rooms.count
  end

  test "a lodge offers accommodation types through the join model" do
    lodge = build_lodge
    type = build_accommodation_type(code: "glamping")
    LodgeAccommodationType.create!(lodge: lodge, accommodation_type: type)

    assert_includes lodge.accommodation_types, type
  end

  test "a lodge cannot offer the same accommodation type twice" do
    lodge = build_lodge
    type = build_accommodation_type(code: "glamping")
    LodgeAccommodationType.create!(lodge: lodge, accommodation_type: type)

    duplicate = LodgeAccommodationType.new(lodge: lodge, accommodation_type: type)

    assert_not duplicate.valid?
  end

  test "name must be present" do
    lodge = Lodge.new(name: "")

    assert_not lodge.valid?
    assert_includes lodge.errors[:name], "can't be blank"
  end
end
