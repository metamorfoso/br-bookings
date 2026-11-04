class CreateRoomsAndBeds < ActiveRecord::Migration[8.1]
  def change
    create_table :rooms, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :lodge, null: false, type: :uuid, foreign_key: true
      t.references :accommodation_type, null: false, type: :uuid, foreign_key: true
      t.string :name, null: false
      t.text :description
      t.jsonb :photos, null: false, default: []
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :rooms, [ :lodge_id, :name ]
    add_index :rooms, :active

    create_table :beds, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :room, null: false, type: :uuid, foreign_key: true
      t.string :kind, null: false, default: "bunk"
      t.string :label
      t.integer :capacity, null: false, default: 1
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :beds, [ :room_id, :active ]
  end
end
