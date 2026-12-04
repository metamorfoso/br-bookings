class AddOneSucceededChargeIndexToPayments < ActiveRecord::Migration[8.1]
  def change
    add_index :payments, :booking_id,
      unique: true,
      where: "kind = 0 AND status = 1",
      name: "index_payments_on_one_succeeded_charge_per_booking"
  end
end
