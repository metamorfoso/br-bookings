require "test_helper"

class Admin::ClosuresTest < ActiveSupport::TestCase
  setup do
    @admin = build_admin_user
    @lodge = build_bookable_lodge
    @bunks = 3.times.map { |i| build_bed(lodge: @lodge, kind: "bunk", label: "Bunk #{i + 1}") }
    @double = build_bed(lodge: @lodge, kind: "double", label: "Double")
    @first = Time.zone.today + 10
    @last = @first + 2
  end

  test "blocks the whole lodge for every night" do
    result = create(scope: "whole_lodge")

    assert_equal 3, result.created
    assert_equal 0, result.skipped
    assert_equal 3, LodgeClosure.where(closure_batch_id: result.batch_id).count
    assert LodgeClosure.where(closure_batch_id: result.batch_id).all?(&:whole_lodge?)
    assert LodgeClosure.where(closure_batch_id: result.batch_id).all? { |c| c.created_by_admin == @admin }
  end

  test "refuses a whole-lodge block over a held bed" do
    booking = build_submitted_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: @bunks.first, night_date: @first)

    assert_raises(Admin::ClosureError) { create(scope: "whole_lodge") }
    assert_equal 0, LodgeClosure.where(lodge_id: @lodge.id).count
  end

  test "blocks a number of beds of one kind" do
    result = create(scope: "beds", bed_kind: "bunk", count: 2)

    rows = LodgeClosure.where(closure_batch_id: result.batch_id)
    assert_equal 6, rows.count
    assert_equal 2, rows.distinct.count(:bed_id)
    assert rows.all? { |row| row.bed.kind == "bunk" }
  end

  test "refuses more beds than are free for the whole range" do
    assert_raises(Admin::ClosureError) do
      create(scope: "beds", bed_kind: "bunk", count: 4)
    end

    assert_equal 0, LodgeClosure.where(lodge_id: @lodge.id).count
  end

  test "does not choose a bed that is held on any night" do
    booking = build_submitted_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: @bunks.first, night_date: @last)

    result = create(scope: "beds", bed_kind: "bunk", count: 2)
    chosen = LodgeClosure.where(closure_batch_id: result.batch_id).distinct.pluck(:bed_id)

    assert_equal 2, chosen.size
    assert_not_includes chosen, @bunks.first.id
  end

  test "skips nights that are already closed" do
    LodgeClosure.create!(lodge: @lodge, bed: nil, date: @first,
                         reason: :maintenance, closure_batch_id: SecureRandom.uuid)

    result = create(scope: "whole_lodge")

    assert_equal 2, result.created
    assert_equal 1, result.skipped
  end

  test "deletes a whole batch" do
    result = create(scope: "beds", bed_kind: "bunk", count: 2)

    deleted = Admin::DeleteClosureBatch.new(result.batch_id).call

    assert_equal 6, deleted
    assert_equal 0, LodgeClosure.where(closure_batch_id: result.batch_id).count
  end

  test "the whole-lodge unique index rejects a duplicate night" do
    LodgeClosure.create!(lodge: @lodge, bed: nil, date: @first, reason: :maintenance)

    # The model's uniqueness validation catches the common case. The partial
    # index is the backstop for a concurrent write, which `insert_all`
    # simulates by skipping validations.
    assert_raises(ActiveRecord::RecordInvalid) do
      LodgeClosure.create!(lodge: @lodge, bed: nil, date: @first, reason: :admin_block)
    end

    assert_raises(ActiveRecord::RecordNotUnique) do
      LodgeClosure.insert_all!([
        {
          id: SecureRandom.uuid,
          lodge_id: @lodge.id,
          bed_id: nil,
          date: @first,
          reason: LodgeClosure.reasons.fetch("admin_block"),
          created_at: Time.current,
          updated_at: Time.current
        }
      ])
    end
  end

  private

  def create(**overrides)
    Admin::CreateClosureBatch.new(
      lodge: @lodge,
      admin: @admin,
      scope: overrides.fetch(:scope, "whole_lodge"),
      first_night: @first,
      last_night: @last,
      bed_kind: overrides[:bed_kind],
      count: overrides[:count],
      reason: "maintenance",
      notes: "Test block"
    ).call
  end
end
