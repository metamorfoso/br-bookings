# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_16_000001) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"
  enable_extension "pgcrypto"

  create_table "accommodation_types", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "code", null: false
    t.string "label", null: false
    t.text "description"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_accommodation_types_on_code", unique: true
  end

  create_table "admin_users", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "email", null: false
    t.string "name", null: false
    t.string "password_digest", null: false
    t.integer "role", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.datetime "last_login_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "otp_secret_ciphertext"
    t.datetime "otp_enabled_at"
    t.jsonb "otp_recovery_code_digests", default: [], null: false
    t.datetime "otp_last_used_at"
    t.index ["email"], name: "index_admin_users_on_email", unique: true
  end

  create_table "bed_assignments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.uuid "bed_id", null: false
    t.date "night_date", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bed_id", "night_date"], name: "index_bed_assignments_on_bed_id_and_night_date", unique: true
    t.index ["bed_id"], name: "index_bed_assignments_on_bed_id"
    t.index ["booking_id"], name: "index_bed_assignments_on_booking_id"
  end

  create_table "beds", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "kind", default: "bunk", null: false
    t.string "label"
    t.integer "capacity", default: 1, null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "lodge_id", null: false
    t.index ["lodge_id", "active"], name: "index_beds_on_lodge_id_and_active"
  end

  create_table "booking_bed_requests", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.string "bed_kind", null: false
    t.integer "bed_count", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id", "bed_kind"], name: "index_booking_bed_requests_on_booking_id_and_bed_kind", unique: true
    t.check_constraint "bed_count > 0"
  end

  create_table "booking_cancellations", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.integer "reason", null: false
    t.text "explanation"
    t.integer "cancelled_by_kind", null: false
    t.uuid "cancelled_by_admin_id"
    t.jsonb "policy_snapshot", default: {}, null: false
    t.integer "policy_snapshot_version", default: 1, null: false
    t.decimal "actual_refund_pct", precision: 5, scale: 2, default: "0.0", null: false
    t.decimal "actual_refund_amount", precision: 10, scale: 2, default: "0.0", null: false
    t.uuid "refund_payment_id"
    t.datetime "cancelled_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id"], name: "index_booking_cancellations_on_booking_id", unique: true
    t.index ["cancelled_by_admin_id"], name: "index_booking_cancellations_on_cancelled_by_admin_id"
    t.index ["refund_payment_id"], name: "index_booking_cancellations_on_refund_payment_id"
  end

  create_table "booking_credit_claims", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.integer "bed_count", null: false
    t.integer "credits", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id"], name: "index_booking_credit_claims_on_booking_id"
  end

  create_table "booking_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.integer "event_type", null: false
    t.integer "actor_kind", null: false
    t.string "actor_identifier"
    t.jsonb "diff_snapshot", default: {}, null: false
    t.text "notes"
    t.datetime "created_at", default: -> { "CURRENT_TIMESTAMP" }, null: false
    t.index ["booking_id", "created_at"], name: "index_booking_events_on_booking_id_and_created_at"
    t.index ["booking_id"], name: "index_booking_events_on_booking_id"
    t.index ["event_type"], name: "index_booking_events_on_event_type"
  end

  create_table "bookings", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "confirmation_token_hash", null: false
    t.datetime "confirmation_token_rotated_at"
    t.string "booking_kind", null: false
    t.integer "price_basis", null: false
    t.uuid "accommodation_type_id"
    t.uuid "lodge_id", null: false
    t.integer "bed_count", default: 0, null: false
    t.integer "status", default: 0, null: false
    t.date "start_date", null: false
    t.date "end_date", null: false
    t.string "contact_name", null: false
    t.string "contact_email", null: false
    t.string "contact_phone", null: false
    t.boolean "is_member_booking", default: false, null: false
    t.decimal "base_price", precision: 10, scale: 2, default: "0.0", null: false
    t.decimal "discount_amount", precision: 10, scale: 2, default: "0.0", null: false
    t.decimal "total", precision: 10, scale: 2, default: "0.0", null: false
    t.string "currency", default: "NZD", null: false
    t.jsonb "discount_snapshot", default: {}, null: false
    t.integer "discount_snapshot_version", default: 1, null: false
    t.jsonb "pricing_snapshot", default: {}, null: false
    t.integer "pricing_snapshot_version", default: 1, null: false
    t.decimal "flat_rate_override", precision: 10, scale: 2
    t.text "flat_rate_reason"
    t.uuid "flat_rate_set_by_admin_id"
    t.datetime "flat_rate_set_at"
    t.text "special_notes"
    t.boolean "requires_admin_approval", default: false, null: false
    t.uuid "approved_by_admin_id"
    t.datetime "approved_at"
    t.datetime "pending_expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "reference", null: false
    t.uuid "room_id"
    t.index ["accommodation_type_id"], name: "index_bookings_on_accommodation_type_id"
    t.index ["approved_by_admin_id"], name: "index_bookings_on_approved_by_admin_id"
    t.index ["confirmation_token_hash"], name: "index_bookings_on_confirmation_token_hash", unique: true
    t.index ["contact_email"], name: "index_bookings_on_contact_email"
    t.index ["flat_rate_set_by_admin_id"], name: "index_bookings_on_flat_rate_set_by_admin_id"
    t.index ["lodge_id", "start_date"], name: "index_bookings_on_lodge_id_and_start_date"
    t.index ["lodge_id"], name: "index_bookings_on_lodge_id"
    t.index ["reference"], name: "index_bookings_on_reference", unique: true
    t.index ["room_id"], name: "index_bookings_on_room_id"
    t.index ["start_date"], name: "index_bookings_on_start_date"
    t.index ["status"], name: "index_bookings_on_status"
    t.check_constraint "booking_kind::text <> 'room'::text OR room_id IS NOT NULL", name: "bookings_room_booking_requires_room"
    t.check_constraint "booking_kind::text = 'room'::text OR room_id IS NULL", name: "bookings_non_room_booking_has_no_room"
  end

  create_table "cancellation_policy_rules", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.integer "days_before_check_in_min", default: 0, null: false
    t.integer "days_before_check_in_max"
    t.decimal "refund_percentage", precision: 5, scale: 2, default: "0.0", null: false
    t.integer "priority", default: 0, null: false
    t.boolean "is_default", default: false, null: false
    t.uuid "lodge_id"
    t.uuid "accommodation_type_id"
    t.date "valid_from", null: false
    t.date "valid_to"
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accommodation_type_id"], name: "index_cancellation_policy_rules_on_accommodation_type_id"
    t.index ["lodge_id", "accommodation_type_id"], name: "idx_on_lodge_id_accommodation_type_id_8c2455a541"
    t.index ["lodge_id"], name: "index_cancellation_policy_rules_on_lodge_id"
  end

  create_table "checkout_attempts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.integer "provider", default: 0, null: false
    t.string "session_id", null: false
    t.string "provider_url"
    t.string "payment_intent_id"
    t.integer "provider_status", default: 0, null: false
    t.integer "payment_status", default: 0, null: false
    t.integer "outcome", default: 0, null: false
    t.integer "application", default: 0, null: false
    t.integer "application_reason"
    t.datetime "applied_at"
    t.datetime "superseded_at"
    t.string "last_event_id"
    t.uuid "payment_id"
    t.integer "provider_amount"
    t.string "provider_currency"
    t.datetime "provider_expires_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id", "created_at"], name: "index_checkout_attempts_on_booking_id_and_created_at"
    t.index ["booking_id"], name: "index_checkout_attempts_on_booking_id"
    t.index ["booking_id"], name: "index_checkout_attempts_on_one_live_attempt_per_booking", unique: true, where: "(superseded_at IS NULL)"
    t.index ["outcome", "application"], name: "index_checkout_attempts_on_outcome_and_application"
    t.index ["payment_id"], name: "index_checkout_attempts_on_payment_id", unique: true, where: "(payment_id IS NOT NULL)"
    t.index ["provider", "session_id"], name: "index_checkout_attempts_on_provider_and_session_id", unique: true
  end

  create_table "line_items", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.integer "kind", null: false
    t.string "description", null: false
    t.decimal "quantity", precision: 10, scale: 2, default: "1.0", null: false
    t.decimal "unit_price", precision: 10, scale: 2, default: "0.0", null: false
    t.decimal "base_price", precision: 10, scale: 2
    t.decimal "discount_amount", precision: 10, scale: 2
    t.decimal "amount", precision: 10, scale: 2, default: "0.0", null: false
    t.integer "display_order", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id", "display_order"], name: "index_line_items_on_booking_id_and_display_order"
    t.index ["booking_id"], name: "index_line_items_on_booking_id"
  end

  create_table "lodge_accommodation_types", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "lodge_id", null: false
    t.uuid "accommodation_type_id", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accommodation_type_id"], name: "index_lodge_accommodation_types_on_accommodation_type_id"
    t.index ["lodge_id", "accommodation_type_id"], name: "index_lodge_accommodation_types_on_lodge_and_type", unique: true
    t.index ["lodge_id"], name: "index_lodge_accommodation_types_on_lodge_id"
  end

  create_table "lodge_closures", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.date "date", null: false
    t.integer "reason", null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "lodge_id", null: false
    t.uuid "bed_id"
    t.uuid "closure_batch_id"
    t.uuid "created_by_admin_id"
    t.uuid "room_id"
    t.index ["bed_id"], name: "index_lodge_closures_on_bed_id"
    t.index ["closure_batch_id"], name: "index_lodge_closures_on_closure_batch_id"
    t.index ["created_by_admin_id"], name: "index_lodge_closures_on_created_by_admin_id"
    t.index ["lodge_id", "bed_id", "date"], name: "index_lodge_closures_on_lodge_and_bed_and_date", unique: true, where: "(bed_id IS NOT NULL)"
    t.index ["lodge_id", "date"], name: "index_lodge_closures_on_whole_lodge_night", unique: true, where: "((bed_id IS NULL) AND (room_id IS NULL))"
    t.index ["lodge_id", "room_id", "date"], name: "index_lodge_closures_on_lodge_and_room_and_date", unique: true, where: "(room_id IS NOT NULL)"
    t.index ["room_id"], name: "index_lodge_closures_on_room_id"
    t.check_constraint "NOT (bed_id IS NOT NULL AND room_id IS NOT NULL)", name: "lodge_closures_single_target"
  end

  create_table "lodges", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "street"
    t.string "city"
    t.string "postcode"
    t.string "region"
    t.string "country"
    t.string "contact_name"
    t.string "contact_phone"
    t.string "contact_email"
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_lodges_on_active"
    t.index ["name"], name: "index_lodges_on_name"
  end

  create_table "member_discounts", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "code", null: false
    t.string "display_name", null: false
    t.text "description"
    t.integer "min_credits", default: 0, null: false
    t.integer "max_credits"
    t.decimal "percentage", precision: 5, scale: 2, default: "0.0", null: false
    t.uuid "lodge_id"
    t.uuid "accommodation_type_id"
    t.date "valid_from", null: false
    t.date "valid_to"
    t.boolean "is_default", default: false, null: false
    t.integer "priority", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["accommodation_type_id"], name: "index_member_discounts_on_accommodation_type_id"
    t.index ["code"], name: "index_member_discounts_on_code", unique: true
    t.index ["lodge_id", "accommodation_type_id"], name: "index_member_discounts_on_lodge_id_and_accommodation_type_id"
    t.index ["lodge_id"], name: "index_member_discounts_on_lodge_id"
  end

  create_table "payments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.string "external_id"
    t.decimal "amount", precision: 10, scale: 2, default: "0.0", null: false
    t.string "currency", default: "NZD", null: false
    t.integer "status", default: 0, null: false
    t.integer "kind", default: 0, null: false
    t.integer "processor", default: 0, null: false
    t.string "stub_reason"
    t.jsonb "raw_response", default: {}, null: false
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.uuid "checkout_attempt_id"
    t.datetime "applied_at"
    t.index ["booking_id", "kind"], name: "index_payments_on_booking_id_and_kind"
    t.index ["booking_id"], name: "index_payments_on_booking_id"
    t.index ["booking_id"], name: "index_payments_on_one_applied_charge_per_booking", unique: true, where: "((kind = 0) AND (status = 1) AND (applied_at IS NOT NULL))"
    t.index ["checkout_attempt_id"], name: "index_payments_on_one_charge_per_attempt", unique: true, where: "((kind = 0) AND (status = 1))"
    t.index ["external_id"], name: "index_payments_on_external_id"
  end

  create_table "policies", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "target_kind", null: false
    t.uuid "target_id", null: false
    t.boolean "allows_whole_target", default: false, null: false
    t.boolean "allows_bed_target", default: true, null: false
    t.uuid "pricing_table_id"
    t.date "valid_from", null: false
    t.date "valid_to"
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "allows_room_target", default: false, null: false
    t.index ["pricing_table_id"], name: "index_policies_on_pricing_table_id"
    t.index ["target_kind", "target_id"], name: "index_policies_on_target_kind_and_target_id", unique: true
  end

  create_table "pricing_overrides", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.text "description"
    t.string "scope_kind", null: false
    t.uuid "scope_id", null: false
    t.date "date_from", null: false
    t.date "date_to", null: false
    t.string "effect_type", null: false
    t.decimal "effect_value", precision: 10, scale: 2
    t.jsonb "applies_to_price_bases"
    t.jsonb "applies_to_member_tiers"
    t.integer "priority", default: 0, null: false
    t.boolean "active", default: true, null: false
    t.text "notes"
    t.uuid "created_by_admin_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_admin_id"], name: "index_pricing_overrides_on_created_by_admin_id"
    t.index ["date_from", "date_to"], name: "index_pricing_overrides_on_date_from_and_date_to"
    t.index ["priority"], name: "index_pricing_overrides_on_priority"
    t.index ["scope_kind", "scope_id"], name: "index_pricing_overrides_on_scope_kind_and_scope_id"
  end

  create_table "pricing_tables", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "scope_kind", null: false
    t.uuid "scope_id", null: false
    t.date "valid_from", null: false
    t.date "valid_to"
    t.boolean "active", default: true, null: false
    t.jsonb "cells", default: {}, null: false
    t.text "notes"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["scope_kind", "scope_id"], name: "index_pricing_tables_on_scope_kind_and_scope_id"
    t.index ["valid_from", "valid_to"], name: "index_pricing_tables_on_valid_from_and_valid_to"
  end

  create_table "room_assignments", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "booking_id", null: false
    t.uuid "room_id", null: false
    t.date "night_date", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["booking_id"], name: "index_room_assignments_on_booking_id"
    t.index ["night_date"], name: "index_room_assignments_on_night_date"
    t.index ["room_id", "night_date"], name: "index_room_assignments_on_room_id_and_night_date", unique: true
    t.index ["room_id"], name: "index_room_assignments_on_room_id"
  end

  create_table "rooms", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.uuid "lodge_id", null: false
    t.string "name", null: false
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.text "description"
    t.index ["lodge_id", "active"], name: "index_rooms_on_lodge_id_and_active"
    t.index ["lodge_id", "name"], name: "index_rooms_on_lodge_id_and_name", unique: true
    t.index ["lodge_id"], name: "index_rooms_on_lodge_id"
  end

  create_table "stripe_events", id: :uuid, default: -> { "gen_random_uuid()" }, force: :cascade do |t|
    t.string "event_id", null: false
    t.string "type", null: false
    t.string "checkout_session_id"
    t.jsonb "payload", default: {}, null: false
    t.datetime "processed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["checkout_session_id"], name: "index_stripe_events_on_checkout_session_id"
    t.index ["event_id"], name: "index_stripe_events_on_event_id", unique: true
    t.index ["processed_at"], name: "index_stripe_events_on_processed_at"
  end

  add_foreign_key "bed_assignments", "beds"
  add_foreign_key "bed_assignments", "bookings"
  add_foreign_key "beds", "lodges"
  add_foreign_key "booking_bed_requests", "bookings"
  add_foreign_key "booking_cancellations", "admin_users", column: "cancelled_by_admin_id"
  add_foreign_key "booking_cancellations", "bookings"
  add_foreign_key "booking_cancellations", "payments", column: "refund_payment_id"
  add_foreign_key "booking_credit_claims", "bookings"
  add_foreign_key "booking_events", "bookings"
  add_foreign_key "bookings", "accommodation_types"
  add_foreign_key "bookings", "admin_users", column: "approved_by_admin_id"
  add_foreign_key "bookings", "admin_users", column: "flat_rate_set_by_admin_id"
  add_foreign_key "bookings", "lodges"
  add_foreign_key "bookings", "rooms"
  add_foreign_key "cancellation_policy_rules", "accommodation_types"
  add_foreign_key "cancellation_policy_rules", "lodges"
  add_foreign_key "checkout_attempts", "bookings"
  add_foreign_key "checkout_attempts", "payments"
  add_foreign_key "line_items", "bookings"
  add_foreign_key "lodge_accommodation_types", "accommodation_types"
  add_foreign_key "lodge_accommodation_types", "lodges"
  add_foreign_key "lodge_closures", "admin_users", column: "created_by_admin_id"
  add_foreign_key "lodge_closures", "beds"
  add_foreign_key "lodge_closures", "lodges"
  add_foreign_key "lodge_closures", "rooms"
  add_foreign_key "member_discounts", "accommodation_types"
  add_foreign_key "member_discounts", "lodges"
  add_foreign_key "payments", "bookings"
  add_foreign_key "payments", "checkout_attempts"
  add_foreign_key "policies", "pricing_tables"
  add_foreign_key "pricing_overrides", "admin_users", column: "created_by_admin_id"
  add_foreign_key "room_assignments", "bookings"
  add_foreign_key "room_assignments", "rooms"
  add_foreign_key "rooms", "lodges"

  create_function :booking_events_immutable, sql_definition: <<-'SQL'
      CREATE OR REPLACE FUNCTION public.booking_events_immutable()
       RETURNS trigger
       LANGUAGE plpgsql
      AS $function$
      BEGIN
        RAISE EXCEPTION 'booking_events is append-only; % is not permitted', TG_OP
          USING ERRCODE = 'restrict_violation';
      END;
      $function$
  SQL

  create_trigger :booking_events_no_update, sql_definition: <<-SQL
      CREATE TRIGGER booking_events_no_update BEFORE DELETE OR UPDATE ON public.booking_events FOR EACH ROW EXECUTE FUNCTION booking_events_immutable()
  SQL
end
