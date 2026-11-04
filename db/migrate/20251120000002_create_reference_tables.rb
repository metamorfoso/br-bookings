class CreateReferenceTables < ActiveRecord::Migration[8.1]
  def change
    enable_extension "pgcrypto" unless extension_enabled?("pgcrypto")

    create_table :lodges, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :name, null: false
      t.text :description
      t.string :street
      t.string :city
      t.string :postcode
      t.string :region
      t.string :country
      t.string :contact_name
      t.string :contact_phone
      t.string :contact_email
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :lodges, :name
    add_index :lodges, :active

    create_table :accommodation_types, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.string :code, null: false
      t.string :label, null: false
      t.text :description
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :accommodation_types, :code, unique: true

    create_table :lodge_accommodation_types, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :lodge, null: false, type: :uuid, foreign_key: true
      t.references :accommodation_type, null: false, type: :uuid, foreign_key: true
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :lodge_accommodation_types,
              [ :lodge_id, :accommodation_type_id ],
              unique: true,
              name: "index_lodge_accommodation_types_on_lodge_and_type"
  end
end
