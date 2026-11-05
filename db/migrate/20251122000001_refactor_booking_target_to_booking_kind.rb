class RefactorBookingTargetToBookingKind < ActiveRecord::Migration[8.1]
  def up
    # There are no existing bookings to backfill. The guard makes the
    # migration safe by construction: it refuses to run against a database
    # that has bookings rather than silently losing them.
    execute <<~SQL.squish
      DO $$ BEGIN
        IF EXISTS (SELECT 1 FROM bookings LIMIT 1) THEN
          RAISE EXCEPTION 'bookings is not empty; this migration assumes no existing records';
        END IF;
      END $$;
    SQL

    rename_column :bookings, :target_kind, :booking_kind
    remove_column :bookings, :target_id
    change_column_null :bookings, :lodge_id, false

    # What was asked for: one row per bed kind in the booking's request,
    # with how many beds of that kind were wanted (domain §3.9a, §11.21).
    #
    # The composite unique index is what the booking_id lookup uses, so the
    # references index is redundant here.
    create_table :booking_bed_requests, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true, index: false
      t.string :bed_kind, null: false
      t.integer :bed_count, null: false
      t.timestamps
    end

    add_index :booking_bed_requests, [ :booking_id, :bed_kind ], unique: true
    add_check_constraint :booking_bed_requests, "bed_count > 0"
  end

  def down
    drop_table :booking_bed_requests

    change_column_null :bookings, :lodge_id, true
    add_column :bookings, :target_id, :uuid
    rename_column :bookings, :booking_kind, :target_kind
  end
end
