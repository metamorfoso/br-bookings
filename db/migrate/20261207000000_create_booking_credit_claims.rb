# Stores the work-party credits a booking claims, per group of beds
# (domain §3.14). A booking made for a family can hold several claims, each
# a number of beds at one credit code.
#
# The public form collects one code per bed and aggregates equal codes into
# one row here, because pricing only ever needs counts per tier. The integer
# column this replaces could not express a mixed party.
class CreateBookingCreditClaims < ActiveRecord::Migration[8.1]
  def up
    create_table :booking_credit_claims, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, type: :uuid, null: false, foreign_key: true
      t.integer :bed_count, null: false
      t.integer :credits, null: false
      t.timestamps
    end

    # One claim per existing member booking that declared credits. A lodge
    # booking has no bed count, so it becomes a single unit; the calculator
    # weights claims by their share of the total either way.
    execute <<~SQL.squish
      INSERT INTO booking_credit_claims (id, booking_id, bed_count, credits, created_at, updated_at)
      SELECT gen_random_uuid(), id, GREATEST(bed_count, 1), member_work_party_credits, NOW(), NOW()
      FROM bookings
      WHERE member_work_party_credits IS NOT NULL
        AND member_work_party_credits > 0
        AND is_member_booking = TRUE
    SQL

    remove_column :bookings, :member_work_party_credits
  end

  def down
    add_column :bookings, :member_work_party_credits, :integer

    execute <<~SQL.squish
      UPDATE bookings
      SET member_work_party_credits = claims.credits
      FROM (
        SELECT booking_id, MAX(credits) AS credits
        FROM booking_credit_claims
        GROUP BY booking_id
      ) claims
      WHERE bookings.id = claims.booking_id
    SQL

    drop_table :booking_credit_claims
  end
end
