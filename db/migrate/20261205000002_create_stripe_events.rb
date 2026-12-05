class CreateStripeEvents < ActiveRecord::Migration[8.1]
  def change
    create_table :stripe_events, id: :uuid do |t|
      t.string :event_id, null: false
      t.string :type, null: false
      t.string :checkout_session_id
      t.jsonb :payload, null: false, default: {}
      t.datetime :processed_at

      t.timestamps
    end

    add_index :stripe_events, :event_id, unique: true
    add_index :stripe_events, :checkout_session_id
    add_index :stripe_events, :processed_at
  end
end
