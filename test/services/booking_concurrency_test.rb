require "test_helper"

# Two bookings race for the last free bed at one lodge (domain §4.5).
#
# This is the test that proves the lodge-scoped advisory lock earns its
# place. Without it, both requests could pass the availability check, and
# the loser would hit the unique index on `(bed_id, night_date)` — a
# `RecordNotUnique` naming a database constraint, rather than a domain
# error the caller can explain ("those beds were just taken").
#
# The test is deliberately not transactional: each submission runs on its
# own connection, so the winner's commit has to be visible to the loser.
# The rows it creates are removed in `teardown`.
class BookingConcurrencyTest < ActiveSupport::TestCase
  # The submissions run on separate connections, so the usual rollback
  # cannot isolate this test. Clean up by hand instead.
  self.use_transactional_tests = false

  setup do
    @booking_ids = []
    @lodge = build_bookable_lodge
    @bed = build_bed(lodge: @lodge, kind: "bunk")
    build_pricing_table(lodge: @lodge)
    @booking_ids = Array.new(2) { create_booking_for_last_bed.id }
  end

  teardown do
    next if @lodge.nil?

    # `booking_events` is append-only at the database level, so row deletes
    # are refused. TRUNCATE bypasses the row trigger; this is the only
    # non-transactional writer in the suite, so no one else's events are
    # committed in this database.
    ActiveRecord::Base.connection.execute("TRUNCATE TABLE booking_events")

    BedAssignment.where(booking_id: @booking_ids).delete_all
    LineItem.where(booking_id: @booking_ids).delete_all
    BookingBedRequest.where(booking_id: @booking_ids).delete_all
    Booking.where(id: @booking_ids).delete_all
    Bed.where(lodge_id: @lodge.id).delete_all
    PricingTable.where(scope_kind: "lodge", scope_id: @lodge.id).delete_all
    Policy.where(target_kind: "lodge", target_id: @lodge.id).delete_all
    @lodge.delete
  end

  test "one of two racing bookings wins the last bed and the other is refused with a domain error" do
    results = race(@booking_ids)

    winners = results.select { |result| result[:outcome] == :success }
    refusals = results.select { |result| result[:error].is_a?(BedRequestUnfulfillable) }
    unexpected = results - winners - refusals

    assert_equal 1, winners.size, "exactly one booking should hold the bed"
    assert_equal 1, refusals.size, "exactly one booking should be refused"
    assert_empty unexpected,
                 "the loser must be refused with a domain error, not a database error: #{unexpected.inspect}"

    winner = Booking.find(winners.first[:booking_id])
    loser = Booking.find(refusals.first[:booking_id])

    assert_predicate winner, :pending_payment?
    assert_equal [ @bed.id ], winner.beds.distinct.map(&:id)
    assert_equal 2, winner.bed_assignments.count # one bed, two nights

    assert_predicate loser, :draft?
    assert_equal 0, loser.bed_assignments.count
    refute loser.booking_events.exists?(event_type: :requested)

    # The bed is held exactly once: the winner's two nights.
    assert_equal 2, BedAssignment.where(bed_id: @bed.id).count
  end

  # The race above asserts the contract, but scheduling alone cannot prove
  # the lock is what serialises the two requests: on a fast machine the
  # first thread may finish before the second reaches the availability
  # check. This test removes that ambiguity by holding the lodge lock on a
  # separate connection, then showing the submission cannot proceed until
  # it is released.
  test "submitting waits for the lodge lock before allocating" do
    lock_held = Queue.new
    release_lock = Queue.new
    submission = Queue.new

    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        Booking.with_advisory_lock!("lodge:#{@lodge.id}") do
          lock_held << true
          release_lock.pop
        end
      end
    end

    lock_held.pop(timeout: 10) || flunk("the lock holder did not acquire the lodge lock")

    submitter = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        BookingSubmitter.new(Booking.find(@booking_ids.first)).call
        submission << :completed
      rescue StandardError => error
        submission << error
      end
    end

    # With the lodge locked elsewhere, the submission is stuck before it
    # reads availability or writes an assignment.
    assert_nil submission.pop(timeout: 1),
               "the submission should block on the lodge lock rather than allocate"
    # Read around the main connection's query cache: the winning write
    # happens on another connection, so a cached `draft` row would otherwise
    # mask the commit.
    assert_predicate Booking.uncached { Booking.find(@booking_ids.first) }, :draft?

    release_lock << true
    assert holder.join(10), "the lock holder did not finish"

    assert_equal :completed, submission.pop(timeout: 10)
    assert_predicate Booking.uncached { Booking.find(@booking_ids.first) }, :pending_payment?
  ensure
    release_lock << true
    [ holder, submitter ].compact.each do |thread|
      thread.kill
      thread.join
    end
  end

  private

  def create_booking_for_last_bed
    booking = build_booking(lodge: @lodge, booking_kind: "bed")
    build_booking_bed_request(booking: booking, bed_kind: "bunk", bed_count: 1)
    booking
  end

  # Starts both submissions behind a barrier so they overlap, then waits for
  # both to finish. Each runs on its own pooled connection; `with_connection`
  # returns it even when the submission raises.
  def race(booking_ids)
    ready = Queue.new
    start = Queue.new
    results = Queue.new

    threads = booking_ids.map do |booking_id|
      Thread.new do
        ready << true
        start.pop

        ActiveRecord::Base.connection_pool.with_connection do
          BookingSubmitter.new(Booking.find(booking_id)).call
          results << { booking_id: booking_id, outcome: :success }
        rescue StandardError => error
          results << { booking_id: booking_id, outcome: :error, error: error }
        end
      end
    end

    booking_ids.size.times do
      ready.pop(timeout: 10) || flunk("a submission thread did not start")
    end
    booking_ids.size.times { start << true }

    joined = threads.map { |thread| thread.join(10) }
    if joined.any?(&:nil?)
      threads.each(&:kill)
      threads.each(&:join)
    end
    assert joined.all?, "a submission thread did not finish within 10 seconds"

    Array.new(booking_ids.size) { results.pop(timeout: 10) || flunk("a submission produced no result") }
  end
end
