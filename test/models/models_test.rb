require "test_helper"

class PolicyTest < ActiveSupport::TestCase
  test "target kind must be a lodge" do
    policy = Policy.new(target_kind: "bed", target_id: SecureRandom.uuid, valid_from: Date.today)

    assert_not policy.valid?
    assert_includes policy.errors[:target_kind], "is not included in the list"
  end

  test "a target can only have one policy" do
    lodge = build_lodge
    Policy.create!(target_kind: "lodge", target_id: lodge.id, valid_from: Date.today)

    duplicate = Policy.new(target_kind: "lodge", target_id: lodge.id, valid_from: Date.today)

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:target_id], "has already been taken"
  end

  test "valid to must not be before valid from" do
    policy = Policy.new(
      target_kind: "lodge",
      target_id: SecureRandom.uuid,
      valid_from: Date.new(2025, 6, 1),
      valid_to: Date.new(2025, 1, 1)
    )

    assert_not policy.valid?
    assert_includes policy.errors[:valid_to], "must be on or after valid_from"
  end

  test "a policy may pin a pricing table" do
    lodge = build_lodge
    table = PricingTable.create!(
      name: "Premium", scope_kind: "lodge", scope_id: lodge.id, valid_from: Date.today
    )
    policy = Policy.create!(
      target_kind: "lodge", target_id: lodge.id, valid_from: Date.today,
      pricing_table: table
    )

    assert_equal table, policy.pricing_table
  end

  test "a policy without a pricing table falls back to the scope lookup" do
    lodge = build_lodge
    policy = Policy.create!(
      target_kind: "lodge", target_id: lodge.id, valid_from: Date.today
    )

    assert_nil policy.pricing_table
  end

  test "a lodge finds its own policy" do
    lodge = build_lodge
    policy = Policy.create!(
      target_kind: "lodge", target_id: lodge.id, valid_from: Date.today,
      allows_whole_target: true
    )

    assert_equal policy, lodge.policy
  end
end

class AdminUserTest < ActiveSupport::TestCase
  test "email is normalised and unique" do
    build_admin_user(email: "Admin@Example.com")

    assert_equal "admin@example.com", AdminUser.last.email

    duplicate = AdminUser.new(email: "  ADMIN@example.com ", name: "Other",
                              password: "a very long password", password_confirmation: "a very long password")

    assert_not duplicate.valid?
    assert_includes duplicate.errors[:email], "has already been taken"
  end

  test "the password is hashed, never stored" do
    admin = build_admin_user(password: "a very long password")

    assert_not_equal "a very long password", admin.password_digest
    assert admin.authenticate("a very long password")
    assert_not admin.authenticate("wrong password")
  end

  test "the role must be a known role" do
    admin = AdminUser.new(email: "x@example.com", name: "X",
                           password: "a very long password",
                           password_confirmation: "a very long password")

    # Rails 8 enums reject an unknown value at assignment time rather than
    # at validation time.
    assert_raises ArgumentError do
      admin.role = "wizard"
    end
  end

  test "super admin is the only role in v1" do
    assert_equal({ "super_admin" => 0 }, AdminUser.roles)
  end
end

class LodgeClosureTest < ActiveSupport::TestCase
  test "reason must be a known reason" do
    closure = LodgeClosure.new(lodge: build_lodge, date: Date.today)

    # Rails 8 enums reject an unknown value at assignment time rather than
    # at validation time.
    assert_raises ArgumentError do
      closure.reason = "meteor"
    end
  end

  test "the same lodge and date cannot be closed twice" do
    lodge = build_lodge
    LodgeClosure.create!(lodge: lodge, date: Date.new(2025, 12, 25), reason: "closed_season")

    duplicate = LodgeClosure.new(lodge: lodge, date: Date.new(2025, 12, 25), reason: "maintenance")

    assert_not duplicate.valid?
  end

  test "a closure may target one bed at the lodge" do
    lodge = build_lodge
    bed = build_bed(lodge: lodge)
    closure = LodgeClosure.create!(lodge: lodge, bed: bed, date: Date.today, reason: "maintenance")

    assert_equal bed, closure.bed
  end

  test "a closure bed must belong to the lodge" do
    closure = LodgeClosure.new(
      lodge: build_lodge,
      bed: build_bed(lodge: build_lodge),
      date: Date.today,
      reason: "maintenance"
    )

    assert_not closure.valid?
    assert_includes closure.errors[:bed], "must belong to the lodge"
  end
end

class PricingOverrideTest < ActiveSupport::TestCase
  test "effect type must be a known effect" do
    override = PricingOverride.new(
      name: "Half off", scope_kind: "lodge", scope_id: SecureRandom.uuid,
      date_from: Date.today, date_to: Date.today, effect_type: "bargain"
    )

    assert_not override.valid?
    assert_includes override.errors[:effect_type], "is not included in the list"
  end

  test "a percentage off override needs a percentage in range" do
    override = PricingOverride.new(
      name: "Half off", scope_kind: "lodge", scope_id: SecureRandom.uuid,
      date_from: Date.today, date_to: Date.today,
      effect_type: "percentage_off", effect_value: BigDecimal("150")
    )

    assert_not override.valid?
    assert_includes override.errors[:effect_value], "must be greater than 0 and at most 100"
  end

  test "a free override needs no effect value" do
    override = PricingOverride.new(
      name: "Free night", scope_kind: "lodge", scope_id: SecureRandom.uuid,
      date_from: Date.today, date_to: Date.today, effect_type: "free"
    )

    assert override.valid?
  end

  test "date to must not be before date from" do
    override = PricingOverride.new(
      name: "Half off", scope_kind: "lodge", scope_id: SecureRandom.uuid,
      date_from: Date.new(2025, 6, 1), date_to: Date.new(2025, 1, 1),
      effect_type: "percentage_off", effect_value: BigDecimal("50")
    )

    assert_not override.valid?
    assert_includes override.errors[:date_to], "must be on or after date_from"
  end
end

class BedAssignmentTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  test "a bed cannot be assigned twice on the same night" do
    bed = build_bed
    booking = build_booking(lodge: @lodge)
    BedAssignment.create!(booking: booking, bed: bed, night_date: Date.new(2025, 12, 1))

    duplicate = BedAssignment.new(booking: build_booking(lodge: @lodge), bed: bed, night_date: Date.new(2025, 12, 1))

    assert_not duplicate.valid?
  end

  test "the same bed can be assigned on a different night" do
    bed = build_bed
    BedAssignment.create!(booking: build_booking(lodge: @lodge), bed: bed, night_date: Date.new(2025, 12, 1))

    other = BedAssignment.new(booking: build_booking(lodge: @lodge), bed: bed, night_date: Date.new(2025, 12, 2))

    assert other.valid?
  end
end

class PaymentTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  test "kind, status and processor must be known values" do
    payment = Payment.new(
      booking: build_booking(lodge: @lodge), kind: "charge", status: "succeeded", processor: "stub",
      amount: BigDecimal("100.00"), currency: "NZD"
    )

    assert payment.valid?

    # Rails 8 enums reject an unknown value at assignment time rather than
    # at validation time.
    assert_raises ArgumentError do
      payment.status = "wishful"
    end
  end

  test "the enum mappings are the documented integers" do
    assert_equal({ "charge" => 0, "refund" => 1, "partial_refund" => 2 }, Payment.kinds)
    assert_equal(
      { "pending" => 0, "succeeded" => 1, "failed" => 2,
        "refunded" => 3, "partially_refunded" => 4 },
      Payment.statuses
    )
    assert_equal({ "stub" => 0, "stripe" => 1, "manual" => 2 }, Payment.processors)
  end

  test "a charge is positive and a refund is negative" do
    charge = Payment.create!(
      booking: build_booking(lodge: @lodge), kind: "charge", status: "succeeded", processor: "stub",
      amount: BigDecimal("100.00"), currency: "NZD"
    )
    refund = Payment.create!(
      booking: charge.booking, kind: "refund", status: "succeeded", processor: "stub",
      amount: BigDecimal("-50.00"), currency: "NZD"
    )

    assert_equal BigDecimal("100.00"), charge.amount
    assert_equal BigDecimal("-50.00"), refund.amount
    assert_includes charge.booking.payments, refund
  end

  test "a charge must be positive and a refund negative" do
    booking = build_booking(lodge: @lodge)

    zero_charge = Payment.new(booking: booking, kind: "charge", status: "succeeded",
                              processor: "stub", amount: BigDecimal("0.00"), currency: "NZD")
    negative_charge = Payment.new(booking: booking, kind: "charge", status: "succeeded",
                                  processor: "stub", amount: BigDecimal("-1.00"), currency: "NZD")
    positive_refund = Payment.new(booking: booking, kind: "refund", status: "succeeded",
                                  processor: "stub", amount: BigDecimal("1.00"), currency: "NZD")
    positive_partial = Payment.new(booking: booking, kind: "partial_refund", status: "succeeded",
                                   processor: "stub", amount: BigDecimal("1.00"), currency: "NZD")

    assert_not zero_charge.valid?
    assert_not negative_charge.valid?
    assert_not positive_refund.valid?
    assert_not positive_partial.valid?
    assert_includes zero_charge.errors[:amount], "must be greater than 0"
    assert_includes positive_refund.errors[:amount], "must be less than 0"
  end

  test "the partial unique index allows an unapplied duplicate but not a second applied charge" do
    booking = build_booking(lodge: @lodge)
    Payment.create!(booking: booking, kind: "charge", status: "succeeded",
                    processor: "stub", amount: BigDecimal("100.00"), currency: "NZD",
                    applied_at: Time.current)

    # A late or duplicate charge is a real row, but it may not apply.
    Payment.create!(booking: booking, kind: "charge", status: "succeeded",
                    processor: "stub", amount: BigDecimal("100.00"), currency: "NZD")

    assert_raises(ActiveRecord::RecordNotUnique) do
      Payment.transaction(requires_new: true) do
        Payment.create!(booking: booking, kind: "charge", status: "succeeded",
                        processor: "stub", amount: BigDecimal("100.00"), currency: "NZD",
                        applied_at: Time.current)
      end
    end
  end
end

class LineItemTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  test "kind must be a known kind" do
    line_item = LineItem.new(
      booking: build_booking(lodge: @lodge), description: "Nope",
      quantity: BigDecimal("1"), amount: BigDecimal("10.00")
    )

    # Rails 8 enums reject an unknown value at assignment time rather than
    # at validation time.
    assert_raises ArgumentError do
      line_item.kind = "bribe"
    end
  end

  test "a discount line contributes negatively" do
    line_item = LineItem.create!(
      booking: build_booking(lodge: @lodge), kind: "discount", description: "Member discount 30%",
      quantity: BigDecimal("1"), amount: BigDecimal("-54.00")
    )

    assert_equal BigDecimal("-54.00"), line_item.amount
  end
end

class BookingCancellationTest < ActiveSupport::TestCase
  # A booking always names the lodge it is for, and a lodge is created when
  # the system is set up (domain §11.19). These tests are not about the
  # lodge, so one is created for the class.
  setup do
    @lodge = build_lodge
  end
  test "a booking can only be cancelled once" do
    booking = build_booking(lodge: @lodge)
    booking.create_booking_cancellation!(
      reason: "guest_requested", cancelled_by_kind: "self_service",
      cancelled_at: Time.current
    )

    duplicate = BookingCancellation.new(
      booking: booking, reason: "other", explanation: "Changed my mind",
      cancelled_by_kind: "self_service", cancelled_at: Time.current
    )

    assert_not duplicate.valid?
  end

  test "the other reason requires an explanation" do
    cancellation = BookingCancellation.new(
      booking: build_booking(lodge: @lodge), reason: "other",
      cancelled_by_kind: "self_service", cancelled_at: Time.current
    )

    assert_not cancellation.valid?
    assert_includes cancellation.errors[:explanation], "is required when the reason is other"
  end

  test "an admin cancellation requires the admin" do
    cancellation = BookingCancellation.new(
      booking: build_booking(lodge: @lodge), reason: "admin_cancelled",
      cancelled_by_kind: "admin", cancelled_at: Time.current
    )

    assert_not cancellation.valid?
    assert_includes cancellation.errors[:cancelled_by_admin], "is required when cancelled by an admin"
  end

  test "a self service cancellation needs no admin" do
    cancellation = BookingCancellation.new(
      booking: build_booking(lodge: @lodge), reason: "guest_requested",
      cancelled_by_kind: "self_service", cancelled_at: Time.current
    )

    assert cancellation.valid?
  end
end
