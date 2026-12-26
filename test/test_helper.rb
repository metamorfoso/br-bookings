ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # The seeded reference data (accommodation types, member discount tiers,
    # cancellation policy rules) must exist in the test database, because
    # tests assert against the same rows a fresh deployment would have.
    #
    # Parallel testing gives each worker its own database, so the seeder has
    # to run *after* the fork, in each worker, against that worker's
    # database. The seeder is idempotent, so this is safe to re-run.
    parallelize_setup do
      ReferenceDataSeeder.call
    end

    # `parallelize_setup` only runs when the suite actually forks. Seed once
    # at load time so a single test file, which runs in one process, sees the
    # reference rows. A per-test `setup` would run inside the test
    # transaction and roll the seed back with the first test.
    ReferenceDataSeeder.call

    # --- Test builders -----------------------------------------------------
    #
    # The domain model has 19 entities with several required associations and
    # non-trivial column defaults. Building them inline in each test would
    # bury the assertion under setup noise, so the builders live here.
    #
    # These are deliberately *builders*, not factories: each one takes
    # explicit overrides and returns an unsaved-or-saved record with no
    # implicit state. There is no global registry and no sequence counter, so
    # tests never depend on creation order.

    def build_lodge(**attributes)
      Lodge.create!(
        name: attributes.fetch(:name, "Test Lodge #{SecureRandom.hex(4)}"),
        **attributes.except(:name)
      )
    end

    def build_accommodation_type(**attributes)
      code = attributes.fetch(:code, "catered")
      AccommodationType.find_or_create_by!(code: code) do |type|
        type.label = attributes.fetch(:label, code.titleize)
      end
    end

    def build_room(lodge: nil, **attributes)
      lodge ||= build_lodge
      Room.create!(
        lodge: lodge,
        name: attributes.fetch(:name, "Room #{SecureRandom.hex(4)}"),
        **attributes.except(:name)
      )
    end

    def build_bed(lodge: nil, **attributes)
      lodge ||= build_lodge
      kind = attributes.fetch(:kind, "bunk")
      Bed.create!(
        lodge: lodge,
        kind: kind,
        capacity: attributes.fetch(:capacity, Bed::DEFAULT_CAPACITY.fetch(kind, 1)),
        **attributes.except(:kind, :capacity)
      )
    end

    def build_admin_user(**attributes)
      password = attributes.fetch(:password, "correct horse battery staple")

      AdminUser.create!(
        email: attributes.fetch(:email, "admin@example.com"),
        name: attributes.fetch(:name, "Test Admin"),
        password: password,
        password_confirmation: attributes.fetch(:password_confirmation, password),
        **attributes.except(:email, :name, :password, :password_confirmation)
      )
    end

    # A booking's request: which bed kinds were asked for, and how many of
    # each (domain §3.9a). The rows are the parts of a single request, so
    # they are written together.
    def build_booking_bed_request(booking:, **attributes)
      BookingBedRequest.create!(
        booking: booking,
        bed_kind: attributes.fetch(:bed_kind, "bunk"),
        bed_count: attributes.fetch(:bed_count, 1)
      )
    end

    # The policy that governs what a lodge offers (domain §3.6a). A lodge
    # with no policy cannot be booked at all.
    def build_policy(lodge:, **attributes)
      Policy.create!(
        target_kind: "lodge",
        target_id: lodge.id,
        allows_whole_target: attributes.fetch(:allows_whole_target, false),
        allows_bed_target: attributes.fetch(:allows_bed_target, true),
        allows_room_target: attributes.fetch(:allows_room_target, false),
        valid_from: attributes.fetch(:valid_from, Date.new(2000, 1, 1)),
        valid_to: attributes.fetch(:valid_to, nil),
        active: attributes.fetch(:active, true)
      )
    end

    # A lodge with a policy that permits bed bookings, which is what the
    # allocation tests need.
    def build_bookable_lodge(**attributes)
      lodge = build_lodge(**attributes.except(:allows_bed_target, :allows_whole_target, :allows_room_target))
      build_policy(
        lodge: lodge,
        allows_bed_target: attributes.fetch(:allows_bed_target, true),
        allows_whole_target: attributes.fetch(:allows_whole_target, false),
        allows_room_target: attributes.fetch(:allows_room_target, false)
      )
      lodge
    end

    # A rate card (domain §3.7). The default cells price both bases, so the
    # pricing tests start from a priceable table and override the rates they
    # care about.
    def build_pricing_table(lodge: nil, accommodation_type: nil, scope_kind: nil, scope_id: nil,
                            name: nil, valid_from: Date.new(2000, 1, 1), valid_to: nil,
                            active: true, cells: nil, **attributes)
      scope_kind ||= accommodation_type.present? ? "accommodation_type" : "lodge"
      scope_id ||= (accommodation_type || lodge || build_lodge).id

      PricingTable.create!(
        name: name || "Rates #{SecureRandom.hex(4)}",
        scope_kind: scope_kind,
        scope_id: scope_id,
        valid_from: valid_from,
        valid_to: valid_to,
        active: active,
        cells: cells || {
          "bed" => { "weekday" => 70.0, "saturday" => 80.0 },
          "lodge" => { "weekday" => 600.0, "saturday" => 700.0 }
        },
        **attributes
      )
    end

    # A time-bounded special (domain §3.8). Both date bounds are inclusive.
    def build_pricing_override(lodge: nil, accommodation_type: nil, scope_kind: nil, scope_id: nil,
                               name: nil, date_from: Date.new(2000, 1, 1),
                               date_to: Date.new(2100, 12, 31), effect_type: "percentage_off",
                               effect_value: 10, priority: 0, active: true,
                               applies_to_price_bases: nil, applies_to_member_tiers: nil,
                               **attributes)
      scope_kind ||= accommodation_type.present? ? "accommodation_type" : "lodge"
      scope_id ||= (accommodation_type || lodge || build_lodge).id

      PricingOverride.create!(
        name: name || "Special #{SecureRandom.hex(4)}",
        scope_kind: scope_kind,
        scope_id: scope_id,
        date_from: date_from,
        date_to: date_to,
        effect_type: effect_type,
        effect_value: effect_value,
        priority: priority,
        active: active,
        applies_to_price_bases: applies_to_price_bases,
        applies_to_member_tiers: applies_to_member_tiers,
        **attributes
      )
    end

    # A discount tier (domain §3.14). The code is unique per row because the
    # model requires it; the seeded tiers are already present.
    def build_member_discount(code: nil, lodge: nil, accommodation_type: nil,
                              min_credits: 1, max_credits: nil, percentage: 10,
                              is_default: false, active: true,
                              valid_from: Date.new(2000, 1, 1), valid_to: nil,
                              **attributes)
      code ||= "TEST#{SecureRandom.hex(4).upcase}"

      MemberDiscount.create!(
        code: code,
        display_name: attributes.fetch(:display_name, code),
        min_credits: min_credits,
        max_credits: max_credits,
        percentage: percentage,
        lodge: lodge,
        accommodation_type: accommodation_type,
        is_default: is_default,
        active: active,
        valid_from: valid_from,
        valid_to: valid_to,
        **attributes.except(:display_name)
      )
    end

    # Builds and prices a draft booking in one step. The caller supplies the
    # beds to price against; without them the pricer reads the booking's
    # assignments (which a test may have written by hand).
    def build_priced_booking(lodge: nil, beds: nil, **attributes)
      lodge ||= beds&.first&.lodge || build_lodge
      booking = build_booking(lodge: lodge, **attributes)

      BookingPricer.new(booking, beds: beds).call
    end

    # A cancellation policy rule (domain §3.15). The default is a global
    # full-refund rule valid from 2000, so tests can override only the
    # fields they care about.
    def build_cancellation_rule(name: nil, days_before_check_in_min: 0,
                                days_before_check_in_max: nil,
                                refund_percentage: 100, priority: 0,
                                lodge: nil, accommodation_type: nil,
                                active: true, valid_from: Date.new(2000, 1, 1),
                                valid_to: nil, **attributes)
      CancellationPolicyRule.create!(
        name: name || "Test rule #{SecureRandom.hex(4)}",
        description: attributes.fetch(:description, "Test cancellation rule"),
        days_before_check_in_min: days_before_check_in_min,
        days_before_check_in_max: days_before_check_in_max,
        refund_percentage: refund_percentage,
        priority: priority,
        lodge: lodge,
        accommodation_type: accommodation_type,
        active: active,
        valid_from: valid_from,
        valid_to: valid_to,
        **attributes.except(:description)
      )
    end

    # A payment row. A charge is positive; a refund is negative. The amount
    # defaults to the booking total, which is what the cancellation tests
    # want for a full refund.
    def build_payment(booking:, amount: nil, kind: "charge", status: "succeeded",
                      processor: "stub", currency: nil, raw_response: { "stub" => true },
                      **attributes)
      sentinel = Object.new
      applied_at = attributes.delete(:applied_at) { sentinel }
      if applied_at.equal?(sentinel)
        applied_at = if kind.to_s == "charge" && status.to_s == "succeeded"
                       Time.current
        end
      end

      Payment.create!(
        booking: booking,
        kind: kind,
        status: status,
        processor: processor,
        amount: amount.nil? ? booking.total : amount,
        currency: currency || booking.currency,
        raw_response: raw_response,
        applied_at: applied_at,
        **attributes
      )
    end
    alias_method :build_charge, :build_payment

    # A provider attempt (architecture/12-payment-confirmation-states.md
    # §5.2). Defaults describe the moment a session is created.
    def build_checkout_attempt(booking:, session_id: nil, provider: "stub",
                               provider_status: "open", payment_status: "unpaid",
                               outcome: "pending", application: "pending",
                               **attributes)
      CheckoutAttempt.create!(
        booking: booking,
        provider: provider,
        session_id: session_id || "cs_#{SecureRandom.hex(12)}",
        provider_status: provider_status,
        payment_status: payment_status,
        outcome: outcome,
        application: application,
        provider_amount: attributes.delete(:provider_amount) {
          (BigDecimal(booking.total.to_s) * 100).round
        },
        provider_currency: attributes.delete(:provider_currency) { booking.currency.downcase },
        provider_expires_at: attributes.delete(:provider_expires_at) { booking.pending_expires_at },
        **attributes
      )
    end

    # A booking in a submitted state, with a future check-in date so the
    # cancellation deadline does not interfere with the test.
    def build_submitted_booking(lodge: nil, status: :pending_payment, **attributes)
      lodge ||= build_lodge
      start_date = attributes.delete(:start_date) || (Time.zone.today + 30)
      end_date = attributes.delete(:end_date) || (start_date + 2)

      build_booking(
        lodge: lodge,
        start_date: start_date,
        end_date: end_date,
        status: status,
        **attributes
      )
    end

    # A confirmed booking with a succeeded charge, ready to cancel.
    def build_confirmed_booking(lodge: nil, total: BigDecimal("100.00"),
                                charged_amount: nil, **attributes)
      booking = build_submitted_booking(
        lodge: lodge,
        status: :confirmed,
        total: total,
        **attributes
      )
      build_charge(booking: booking, amount: charged_amount || total)
      booking
    end

    # Builds (without saving) a booking. Use this for validation tests.
    def new_booking(**attributes)
      build_booking_record(attributes).tap { |booking| booking.validate }
    end

    def build_booking(**attributes)
      build_booking_record(attributes).tap(&:save!)
    end

    def build_booking_record(attributes)
      lodge = attributes[:lodge]
      booking_kind = attributes.fetch(:booking_kind, "bed")
      bed_count = attributes.fetch(:bed_count, booking_kind == "room" ? 0 : 1)

      booking = Booking.new(
        confirmation_token_hash: attributes.fetch(:confirmation_token_hash, SecureRandom.hex(32)),
        booking_kind: booking_kind,
        price_basis: attributes.fetch(:price_basis, booking_kind),
        lodge: lodge,
        bed_count: bed_count,
        start_date: attributes.fetch(:start_date, Date.new(2025, 12, 1)),
        end_date: attributes.fetch(:end_date, Date.new(2025, 12, 3)),
        contact_name: attributes.fetch(:contact_name, "Test Booker"),
        contact_email: attributes.fetch(:contact_email, "booker@example.com"),
        contact_phone: attributes.fetch(:contact_phone, "021 555 0123"),
        **attributes.except(
          :confirmation_token_hash, :booking_kind, :price_basis,
          :lodge, :bed_count, :start_date, :end_date,
          :contact_name, :contact_email, :contact_phone,
          :member_work_party_credits, :credit_claims
        )
      )

      # `member_work_party_credits:` is the shorthand most tests use for "one
      # claim covering the booking". The real column is gone; tests that
      # exercise mixed claims pass `credit_claims:` instead.
      credits = attributes[:member_work_party_credits]
      if credits.to_i.positive?
        booking.credit_claims.build(credits: credits, bed_count: bed_count)
      end

      Array(attributes[:credit_claims]).each do |claim|
        booking.credit_claims.build(
          credits: claim[:credits] || claim["credits"],
          bed_count: claim[:bed_count] || claim["bed_count"]
        )
      end

      booking
    end

    # A kwargs hash for `BookingCreator.new(**...)` (decision D4 in
    # architecture/08-booking-creation-plan.md). The default is a small bed
    # booking with valid dates and contact details; tests override the piece
    # they are exercising.
    def build_creator_intake(lodge:, **overrides)
      start_date = overrides.fetch(:start_date, Time.zone.today + 30)
      end_date = overrides.fetch(:end_date, start_date + 2)

      {
        lodge: lodge,
        booking_kind: "bed",
        requests: { "bunk" => 1, "double" => 1 },
        start_date: start_date,
        end_date: end_date,
        contact_name: "Creator Booker",
        contact_email: "creator@example.com",
        contact_phone: "021 555 0100"
      }.merge(overrides)
    end

    # Payment seam helpers (architecture/12-payment-confirmation-states.md
    # §13). The fake is per test; `with_provider` installs it for the block.
    def build_fake_provider
      Payments::Providers::Fake.new
    end

    # Performs every unprocessed inbox event directly. This still runs the
    # real ProcessPaymentJob and ReconcileAttempt; it only skips the queue,
    # which the test adapter would otherwise hold.
    def perform_payment_jobs
      StripeEvent.where(processed_at: nil).find_each do |event|
        Payments::ProcessPaymentJob.new.perform(event.id)
      end
    end

    # A complete, valid version-1 `pricing_snapshot` payload (domain §6.2).
    # Amounts are strings — that is required, not incidental.
    def pricing_snapshot_payload(**overrides)
      {
        "computed_at" => "2025-11-15T10:30:00Z",
        "target" => {
          "kind" => "lodge",
          "id" => SecureRandom.uuid,
          "label" => "Lodge X",
          "lodge_id" => SecureRandom.uuid
        },
        "price_basis" => "bed",
        "beds_occupied" => 5,
        "bed_capacities" => [ 1, 1, 1, 1, 2 ],
        "accommodation_type" => "self_catered",
        "flat_rate_override_applied" => false,
        "base_pricing" => {
          "table_id" => SecureRandom.uuid,
          "table_name" => "Lodge X — Summer 2025",
          "scope_kind" => "lodge",
          "matched_cell" => "bed.saturday",
          "policy_id" => SecureRandom.uuid,
          "policy_pricing_table_id" => nil
        },
        "member_discount" => {
          "tier_code" => "RM60",
          "tier_display_name" => "6 days work party",
          "tier_description" => "You've done 6 working bee days this year, so you qualify for a 30% discount.",
          "percentage" => 30,
          "rule_id" => SecureRandom.uuid,
          "rule_was_default" => true,
          "claimed_credits" => 6
        },
        "overrides_applied" => [
          {
            "override_id" => SecureRandom.uuid,
            "name" => "Labour Weekend 2025 — 50% off",
            "description" => "50% off all stays at Lodge X over Labour Weekend.",
            "effect_type" => "percentage_off",
            "effect_value" => 50,
            "computed_discount" => "28.00"
          }
        ],
        "nights" => [
          {
            "date" => "2025-11-15",
            "night_type" => "saturday",
            "beds" => 5,
            "base_price" => "160.00",
            "base_price_basis" => "bed_rate",
            "member_discount_pct" => 30,
            "member_discount_amount" => "48.00",
            "override_discount_amount" => "28.00",
            "final_price" => "84.00"
          }
        ],
        "subtotal" => "300.00",
        "member_discount_total" => "90.00",
        "override_discount_total" => "28.00",
        "total" => "182.00",
        "currency" => "NZD",
        "flat_rate_override_amount" => nil
      }.merge(overrides.transform_keys(&:to_s))
    end

    def discount_snapshot_payload(**overrides)
      {
        "tier_code" => "RM60",
        "tier_display_name" => "6 days work party",
        "tier_description" => "You've done 6 working bee days this year, so you qualify for a 30% discount.",
        "claimed_credits" => 6,
        "percentage" => 30,
        "rule_id" => SecureRandom.uuid,
        "rule_was_default" => true,
        "computed_at" => "2025-11-15T10:30:00Z"
      }.merge(overrides.transform_keys(&:to_s))
    end

    # A complete, valid version-2 `discount_snapshot` payload (domain §6.1).
    # Version 2 keeps one claim row per group of beds instead of one tier on
    # the snapshot.
    def discount_snapshot_v2_payload(claims: nil, **overrides)
      {
        "computed_at" => "2025-11-15T10:30:00Z",
        "claims" => claims || [ discount_claim_payload ]
      }.merge(overrides.transform_keys(&:to_s))
    end

    def discount_claim_payload(**overrides)
      {
        "credits" => 6,
        "beds" => 2,
        "tier_code" => "RM60",
        "tier_display_name" => "6 days work party",
        "tier_description" => "You've done 6 working bee days this year, so you qualify for a 30% discount.",
        "percentage" => 30,
        "rule_id" => SecureRandom.uuid,
        "rule_was_default" => true,
        "discount_amount" => "60.00"
      }.merge(overrides.transform_keys(&:to_s))
    end

    # A version-2 `pricing_snapshot` payload: the version 1 top-level keys, with
    # `member_discount` carrying per-claim rows (domain §6.2).
    def pricing_snapshot_v2_payload(**overrides)
      pricing_snapshot_payload(
        "member_discount" => {
          "effective_percentage" => 30.0,
          "claims" => [ discount_claim_payload("discount_amount" => "90.00") ]
        },
        **overrides
      )
    end

    def policy_snapshot_payload(**overrides)
      {
        "applied_rule_id" => SecureRandom.uuid,
        "applied_rule_name" => "Half refund (7–13 days out)",
        "applied_rule_description" => "Cancel between 7 and 13 days before arrival and half your booking comes back to you.",
        "matched_via" => "default",
        "days_until_check_in" => 9,
        "computed_refund_pct" => 50,
        "refund_amount" => "35.00",
        "actual_refund_pct" => 50,
        "override_reason" => nil
      }.merge(overrides.transform_keys(&:to_s))
    end
  end
end

# Admin request helpers. Only integration tests have `post` and friends, so
# the helper lives on that class rather than on every test case.
class ActionDispatch::IntegrationTest
  def sign_in_admin(admin = nil)
    admin ||= build_admin_user
    post admin_login_path, params: { email: admin.email, password: admin.password }
    admin
  end
end
