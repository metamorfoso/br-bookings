class AddAttemptToPayments < ActiveRecord::Migration[8.1]
  def up
    add_column :payments, :checkout_attempt_id, :uuid
    add_column :payments, :applied_at, :datetime

    # History: every succeeded charge on a confirmed booking was applied by
    # definition before this change (architecture/12-payment-confirmation-
    # states.md §5.5). Without the backfill the new applied-charge index
    # holds vacuously and history reads as unapplied.
    execute <<~SQL
      UPDATE payments
      SET applied_at = processed_at
      FROM bookings
      WHERE payments.booking_id = bookings.id
        AND payments.kind = 0
        AND payments.status = 1
        AND bookings.status = 3
    SQL

    remove_index :payments, name: "index_payments_on_one_succeeded_charge_per_booking"

    add_index :payments, :checkout_attempt_id,
      unique: true,
      where: "kind = 0 AND status = 1",
      name: "index_payments_on_one_charge_per_attempt"

    add_index :payments, :booking_id,
      unique: true,
      where: "kind = 0 AND status = 1 AND applied_at IS NOT NULL",
      name: "index_payments_on_one_applied_charge_per_booking"

    add_foreign_key :payments, :checkout_attempts
  end

  def down
    remove_foreign_key :payments, :checkout_attempts
    remove_index :payments, name: "index_payments_on_one_applied_charge_per_booking"
    remove_index :payments, name: "index_payments_on_one_charge_per_attempt"
    add_index :payments, :booking_id,
      unique: true,
      where: "kind = 0 AND status = 1",
      name: "index_payments_on_one_succeeded_charge_per_booking"
    remove_column :payments, :applied_at
    remove_column :payments, :checkout_attempt_id
  end
end
