class CreateCheckoutAttempts < ActiveRecord::Migration[8.1]
  def change
    create_table :checkout_attempts, id: :uuid do |t|
      t.references :booking, type: :uuid, null: false, foreign_key: true

      # Provider truth (architecture/12-payment-confirmation-states.md §5.2).
      t.integer :provider, null: false, default: 0
      t.string :session_id, null: false
      t.string :provider_url
      t.string :payment_intent_id
      t.integer :provider_status, null: false, default: 0
      t.integer :payment_status, null: false, default: 0
      t.integer :outcome, null: false, default: 0

      # Booking application, a separate dimension from provider truth.
      t.integer :application, null: false, default: 0
      t.integer :application_reason
      t.datetime :applied_at
      t.datetime :superseded_at
      t.string :last_event_id
      t.uuid :payment_id
      t.integer :provider_amount
      t.string :provider_currency
      t.datetime :provider_expires_at

      t.timestamps
    end

    add_index :checkout_attempts, %i[provider session_id], unique: true
    add_index :checkout_attempts, :booking_id,
      unique: true,
      where: "superseded_at IS NULL",
      name: "index_checkout_attempts_on_one_live_attempt_per_booking"
    add_index :checkout_attempts, %i[booking_id created_at]
    add_index :checkout_attempts, %i[outcome application]
    add_index :checkout_attempts, :payment_id,
      unique: true,
      where: "payment_id IS NOT NULL"
    add_foreign_key :checkout_attempts, :payments
  end
end
