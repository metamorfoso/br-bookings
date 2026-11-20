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
        valid_from: attributes.fetch(:valid_from, Date.new(2000, 1, 1)),
        valid_to: attributes.fetch(:valid_to, nil),
        active: attributes.fetch(:active, true)
      )
    end

    # A lodge with a policy that permits bed bookings, which is what the
    # allocation tests need.
    def build_bookable_lodge(**attributes)
      lodge = build_lodge(**attributes.except(:allows_bed_target, :allows_whole_target))
      build_policy(
        lodge: lodge,
        allows_bed_target: attributes.fetch(:allows_bed_target, true),
        allows_whole_target: attributes.fetch(:allows_whole_target, false)
      )
      lodge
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

      Booking.new(
        confirmation_token_hash: attributes.fetch(:confirmation_token_hash, SecureRandom.hex(32)),
        booking_kind: booking_kind,
        price_basis: attributes.fetch(:price_basis, booking_kind),
        lodge: lodge,
        bed_count: attributes.fetch(:bed_count, 1),
        start_date: attributes.fetch(:start_date, Date.new(2025, 12, 1)),
        end_date: attributes.fetch(:end_date, Date.new(2025, 12, 3)),
        contact_name: attributes.fetch(:contact_name, "Test Booker"),
        contact_email: attributes.fetch(:contact_email, "booker@example.com"),
        contact_phone: attributes.fetch(:contact_phone, "021 555 0123"),
        **attributes.except(
          :confirmation_token_hash, :booking_kind, :price_basis,
          :lodge, :bed_count, :start_date, :end_date,
          :contact_name, :contact_email, :contact_phone
        )
      )
    end

    # A complete, valid `pricing_snapshot` payload (domain §6.2). Amounts are
    # strings — that is required, not incidental.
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
        "party_size" => 2,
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
