require "test_helper"

class BedTest < ActiveSupport::TestCase
  test "kind must be one of the known kinds" do
    Bed::KINDS.each do |kind|
      bed = Bed.new(room: build_room, kind: kind, capacity: 1)
      assert bed.valid?, "expected #{kind} to be an allowed kind"
    end
  end

  test "kind rejects an unknown value" do
    bed = Bed.new(room: build_room, kind: "pod", capacity: 1)

    assert_not bed.valid?
    assert_includes bed.errors[:kind], "is not included in the list"
  end

  test "kind defaults to bunk" do
    bed = Bed.new(room: build_room, capacity: 1)

    assert_equal "bunk", bed.kind
  end

  test "capacity must be greater than zero" do
    bed = Bed.new(room: build_room, kind: "bunk", capacity: 0)

    assert_not bed.valid?
    assert_includes bed.errors[:capacity], "must be greater than 0"
  end

  test "capacity must be a positive integer" do
    bed = Bed.new(room: build_room, kind: "bunk", capacity: 1.5)

    assert_not bed.valid?
    assert_includes bed.errors[:capacity], "must be an integer"
  end

  test "capacity is authoritative and need not agree with kind" do
    # A double bed set up as a single for a season is legitimate; capacity
    # is stored, not derived from kind (domain §3.5).
    bed = build_bed(kind: "double", capacity: 1)

    assert_equal 1, bed.capacity
  end

  test "default capacity map covers every kind" do
    assert_equal Bed::KINDS.sort, Bed::DEFAULT_CAPACITY.keys.sort
  end

  test "default capacity map has the documented values" do
    expected = {
      "bunk" => 1, "single" => 1, "double" => 2, "queen" => 2,
      "king" => 2, "sofa" => 2, "triple" => 3, "other" => 1
    }

    assert_equal expected, Bed::DEFAULT_CAPACITY
  end

  test "other is the escape hatch for unusual sleeping arrangements" do
    bed = build_bed(kind: "other", label: "Convertible futon")

    assert_equal "other", bed.kind
    assert_equal "Convertible futon", bed.label
  end
end
