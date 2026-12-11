require "test_helper"

# Both services take a transaction-scoped PostgreSQL advisory lock. The
# transactional fixture normally supplies an open transaction, which hides a
# missing one, so these tests run without that wrapper. This is the same call
# stack a real request sees.
class AdvisoryLockOutsideTransactionTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @lodge = build_bookable_lodge
    @admin = build_admin_user
  end

  teardown do
    return if @lodge.nil?

    Booking.where(lodge_id: @lodge.id).delete_all
    LodgeClosure.where(lodge_id: @lodge.id).delete_all
    Bed.where(lodge_id: @lodge.id).delete_all
    Policy.where(target_kind: "lodge", target_id: @lodge.id).delete_all
    @lodge.delete
    @admin&.delete
  end

  test "draft discard takes the lodge lock without an outer transaction" do
    start = Time.zone.today + 10
    booking = build_booking(lodge: @lodge, start_date: start, end_date: start + 2)
    id = booking.id

    assert_nothing_raised { DraftDiscarder.new(booking, actor: :self_service).call }

    assert_nil Booking.find_by(id: id)
  end

  test "closure creation takes the lodge lock without an outer transaction" do
    build_bed(lodge: @lodge, kind: "bunk")
    first = Time.zone.today + 10
    last = first + 1

    result = Admin::CreateClosureBatch.new(
      lodge: @lodge,
      admin: @admin,
      scope: "whole_lodge",
      first_night: first,
      last_night: last,
      reason: "maintenance"
    ).call

    assert_equal 2, result.created
    assert_equal 2, LodgeClosure.where(closure_batch_id: result.batch_id).count
  end
end
