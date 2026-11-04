class CreatePricingTables < ActiveRecord::Migration[8.1]
  def change
    create_table :pricing_tables, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :name, null: false
      t.string :scope_kind, null: false
      t.uuid :scope_id, null: false
      t.date :valid_from, null: false
      t.date :valid_to
      t.boolean :active, null: false, default: true
      t.jsonb :cells, null: false, default: {}
      t.text :notes
      t.timestamps
    end

    add_index :pricing_tables, [ :scope_kind, :scope_id ]
    add_index :pricing_tables, [ :valid_from, :valid_to ]

    create_table :pricing_overrides, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :name, null: false
      t.text :description
      t.string :scope_kind, null: false
      t.uuid :scope_id, null: false
      t.date :date_from, null: false
      t.date :date_to, null: false
      t.string :effect_type, null: false
      t.decimal :effect_value, precision: 10, scale: 2
      t.jsonb :applies_to_price_bases
      t.jsonb :applies_to_member_tiers
      t.integer :priority, null: false, default: 0
      t.boolean :active, null: false, default: true
      t.text :notes
      t.references :created_by_admin, type: :uuid, foreign_key: { to_table: :admin_users }
      t.timestamps
    end

    add_index :pricing_overrides, [ :scope_kind, :scope_id ]
    add_index :pricing_overrides, [ :date_from, :date_to ]
    add_index :pricing_overrides, :priority
  end
end
