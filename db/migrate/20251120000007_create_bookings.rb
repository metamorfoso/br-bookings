class CreateBookings < ActiveRecord::Migration[8.1]
  def change
    create_table :bookings, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :confirmation_token_hash, null: false
      t.datetime :confirmation_token_rotated_at

      t.string :target_kind, null: false
      t.uuid :target_id, null: false
      t.integer :price_basis, null: false
      t.references :accommodation_type, type: :uuid, foreign_key: true
      t.references :room, type: :uuid, foreign_key: true
      t.references :lodge, type: :uuid, foreign_key: true
      t.integer :bed_count, null: false, default: 0

      t.integer :status, null: false, default: 0

      t.date :start_date, null: false
      t.date :end_date, null: false
      t.integer :party_size, null: false, default: 1

      t.string :contact_name, null: false
      t.string :contact_email, null: false
      t.string :contact_phone, null: false

      t.boolean :is_member_booking, null: false, default: false
      t.integer :member_work_party_credits

      t.decimal :base_price, precision: 10, scale: 2, null: false, default: 0
      t.decimal :discount_amount, precision: 10, scale: 2, null: false, default: 0
      t.decimal :total, precision: 10, scale: 2, null: false, default: 0
      t.string :currency, null: false, default: "NZD"

      t.jsonb :discount_snapshot, null: false, default: {}
      t.integer :discount_snapshot_version, null: false, default: 1
      t.jsonb :pricing_snapshot, null: false, default: {}
      t.integer :pricing_snapshot_version, null: false, default: 1

      t.decimal :flat_rate_override, precision: 10, scale: 2
      t.text :flat_rate_reason
      t.references :flat_rate_set_by_admin, type: :uuid, foreign_key: { to_table: :admin_users }
      t.datetime :flat_rate_set_at

      t.text :special_notes

      t.boolean :requires_admin_approval, null: false, default: false
      t.references :approved_by_admin, type: :uuid, foreign_key: { to_table: :admin_users }
      t.datetime :approved_at

      t.datetime :pending_expires_at

      t.timestamps
    end

    add_index :bookings, :confirmation_token_hash, unique: true
    add_index :bookings, :contact_email
    add_index :bookings, :status
    add_index :bookings, :start_date
    add_index :bookings, [ :room_id, :start_date ]
    add_index :bookings, [ :lodge_id, :start_date ]

    # The occupancy record. One row per bed per night.
    create_table :bed_assignments, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true
      t.references :bed, null: false, type: :uuid, foreign_key: true
      t.date :night_date, null: false
      t.timestamps
    end

    # The structural double-booking prevention (domain §3.10).
    add_index :bed_assignments, [ :bed_id, :night_date ], unique: true

    create_table :line_items, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true
      t.integer :kind, null: false
      t.string :description, null: false
      t.decimal :quantity, precision: 10, scale: 2, null: false, default: 1
      t.decimal :unit_price, precision: 10, scale: 2, null: false, default: 0
      t.decimal :base_price, precision: 10, scale: 2
      t.decimal :discount_amount, precision: 10, scale: 2
      t.decimal :amount, precision: 10, scale: 2, null: false, default: 0
      t.integer :display_order, null: false, default: 0
      t.timestamps
    end

    add_index :line_items, [ :booking_id, :display_order ]

    create_table :payments, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true
      t.string :external_id
      t.decimal :amount, precision: 10, scale: 2, null: false, default: 0
      t.string :currency, null: false, default: "NZD"
      t.integer :status, null: false, default: 0
      t.integer :kind, null: false, default: 0
      t.integer :processor, null: false, default: 0
      t.string :stub_reason
      t.jsonb :raw_response, null: false, default: {}
      t.datetime :processed_at
      t.timestamps
    end

    add_index :payments, :external_id
    add_index :payments, [ :booking_id, :kind ]

    create_table :booking_cancellations, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      # One cancellation record per booking, ever (domain §3.11).
      t.references :booking, null: false, type: :uuid, foreign_key: true, index: { unique: true }
      t.integer :reason, null: false
      t.text :explanation
      t.integer :cancelled_by_kind, null: false
      t.references :cancelled_by_admin, type: :uuid, foreign_key: { to_table: :admin_users }
      t.jsonb :policy_snapshot, null: false, default: {}
      t.integer :policy_snapshot_version, null: false, default: 1
      t.decimal :actual_refund_pct, precision: 5, scale: 2, null: false, default: 0
      t.decimal :actual_refund_amount, precision: 10, scale: 2, null: false, default: 0
      t.references :refund_payment, type: :uuid, foreign_key: { to_table: :payments }
      t.datetime :cancelled_at, null: false
      t.timestamps
    end

    create_table :booking_events, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true
      t.integer :event_type, null: false
      t.integer :actor_kind, null: false
      t.string :actor_identifier
      t.jsonb :diff_snapshot, null: false, default: {}
      t.text :notes
      # Append-only: no updated_at. The row is written once and never changed.
      t.datetime :created_at, null: false, default: -> { "CURRENT_TIMESTAMP" }
    end

    add_index :booking_events, [ :booking_id, :created_at ]
    add_index :booking_events, :event_type
  end
end
