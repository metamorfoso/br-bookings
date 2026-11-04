class CreatePoliciesAndRules < ActiveRecord::Migration[8.1]
  def change
    create_table :policies, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :target_kind, null: false
      t.uuid :target_id, null: false
      t.boolean :allows_whole_target, null: false, default: false
      t.boolean :allows_bed_target, null: false, default: true
      t.references :pricing_table, type: :uuid, foreign_key: true
      t.date :valid_from, null: false
      t.date :valid_to
      t.boolean :active, null: false, default: true
      t.text :notes
      t.timestamps
    end

    add_index :policies, [ :target_kind, :target_id ], unique: true

    create_table :member_discounts, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :code, null: false
      t.string :display_name, null: false
      t.text :description
      t.integer :min_credits, null: false, default: 0
      t.integer :max_credits
      t.decimal :percentage, precision: 5, scale: 2, null: false, default: 0
      t.references :lodge, type: :uuid, foreign_key: true
      t.references :accommodation_type, type: :uuid, foreign_key: true
      t.date :valid_from, null: false
      t.date :valid_to
      t.boolean :is_default, null: false, default: false
      t.integer :priority, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.text :notes
      t.timestamps
    end

    add_index :member_discounts, :code, unique: true
    add_index :member_discounts, [ :lodge_id, :accommodation_type_id ]

    create_table :cancellation_policy_rules, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :name, null: false
      t.text :description
      t.integer :days_before_check_in_min, null: false, default: 0
      t.integer :days_before_check_in_max
      t.decimal :refund_percentage, precision: 5, scale: 2, null: false, default: 0
      t.integer :priority, null: false, default: 0
      t.boolean :is_default, null: false, default: false
      t.references :lodge, type: :uuid, foreign_key: true
      t.references :accommodation_type, type: :uuid, foreign_key: true
      t.date :valid_from, null: false
      t.date :valid_to
      t.boolean :active, null: false, default: true
      t.text :notes
      t.timestamps
    end

    add_index :cancellation_policy_rules, [ :lodge_id, :accommodation_type_id ]

    create_table :room_closures, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :room, null: false, type: :uuid, foreign_key: true
      t.date :date, null: false
      t.integer :reason, null: false
      t.decimal :custom_price_per_night, precision: 10, scale: 2
      t.text :notes
      t.timestamps
    end

    add_index :room_closures, [ :room_id, :date ], unique: true
  end
end
