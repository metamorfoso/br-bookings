require "test_helper"

class BedTest < ActiveSupport::TestCase
  test "kind must be one of the known kinds" do
    Bed::KINDS.each do |kind|
      bed = Bed.new(lodge: build_lodge, kind: kind, capacity: 1)
      assert bed.valid?, "expected #{kind} to be an allowed kind"
    end
  end

  test "kind rejects an unknown value" do
    bed = Bed.new(lodge: build_lodge, kind: "pod", capacity: 1)

    assert_not bed.valid?
    assert_includes bed.errors[:kind], "is not included in the list"
  end

  test "kind defaults to bunk" do
    bed = Bed.new(lodge: build_lodge, capacity: 1)

    assert_equal "bunk", bed.kind
  end

  test "capacity must be greater than zero" do
    bed = Bed.new(lodge: build_lodge, kind: "bunk", capacity: 0)

    assert_not bed.valid?
    assert_includes bed.errors[:capacity], "must be greater than 0"
  end

  test "capacity must be a positive integer" do
    bed = Bed.new(lodge: build_lodge, kind: "bunk", capacity: 1.5)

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

  test "a bed belongs directly to a lodge" do
    lodge = build_lodge
    bed = build_bed(lodge: lodge)

    assert_equal lodge, bed.lodge
  end
end

class LodgeTest < ActiveSupport::TestCase
  test "beds total counts the beds at the lodge" do
    lodge = build_lodge
    3.times { build_bed(lodge: lodge, kind: "bunk") }
    build_bed(lodge: lodge, kind: "double", capacity: 2)

    assert_equal 4, lodge.beds_total
  end

  test "people capacity sums the capacities of the beds" do
    lodge = build_lodge
    3.times { build_bed(lodge: lodge, kind: "bunk", capacity: 1) }
    build_bed(lodge: lodge, kind: "double", capacity: 2)

    assert_equal 5, lodge.people_capacity
  end

  test "a lodge with four bunks and one double has five beds and six places" do
    lodge = build_lodge
    4.times { build_bed(lodge: lodge, kind: "bunk", capacity: 1) }
    build_bed(lodge: lodge, kind: "double", capacity: 2)

    assert_equal 5, lodge.beds_total
    assert_equal 6, lodge.people_capacity
  end
end
