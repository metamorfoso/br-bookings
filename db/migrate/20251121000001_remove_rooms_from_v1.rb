class RemoveRoomsFromV1 < ActiveRecord::Migration[8.1]
  def change
    # Existing beds and room closures cannot be represented without rooms.
    # The v1 model has no room hierarchy, so preserve lodge-level closures
    # that can be mapped to a lodge and discard room-specific closures.
    execute <<~SQL.squish
      ALTER TABLE room_closures ADD COLUMN lodge_id uuid
    SQL
    execute <<~SQL.squish
      UPDATE room_closures
      SET lodge_id = (
        SELECT rooms.lodge_id
        FROM rooms
        WHERE rooms.id = room_closures.room_id
      )
    SQL
    execute "DELETE FROM room_closures WHERE lodge_id IS NULL"

    # Legacy room-scoped pricing/policy rows have no roomless equivalent.
    execute "DELETE FROM pricing_tables WHERE scope_kind = 'room'"
    execute "DELETE FROM pricing_overrides WHERE scope_kind = 'room'"
    execute "DELETE FROM policies WHERE target_kind = 'room'"

    # Legacy enum values used integer 1 for room_charge and integer 2 for
    # lodge_charge. The roomless enum assigns lodge_charge to integer 1;
    # legacy room charges have no roomless equivalent and are removed.
    execute "DELETE FROM line_items WHERE kind = 1"
    execute <<~SQL.squish
      UPDATE line_items
      SET kind = kind - 1
      WHERE kind >= 2
    SQL

    # Legacy room-targeted bookings cannot be represented without rooms.
    # Keep only bookings whose target is already a bed or lodge.
    execute <<~SQL.squish
      DELETE FROM bookings
      WHERE target_kind = 'room'
    SQL

    remove_index :bookings, column: :room_id
    remove_column :bookings, :room_id, :uuid, null: false

    remove_index :room_closures, column: :room_id
    remove_column :room_closures, :room_id, :uuid, null: false
    remove_column :room_closures, :custom_price_per_night, :decimal, precision: 10, scale: 2

    add_column :beds, :lodge_id, :uuid

    execute <<~SQL.squish
      UPDATE beds
      SET lodge_id = rooms.lodge_id
      FROM rooms
      WHERE rooms.id = beds.room_id
    SQL

    remove_index :beds, column: :room_id
    remove_column :beds, :room_id, :uuid
    add_index :beds, [ :lodge_id, :active ]
    add_foreign_key :beds, :lodges
    change_column_null :beds, :lodge_id, false

    drop_table :rooms

    rename_table :room_closures, :lodge_closures
    add_column :lodge_closures, :bed_id, :uuid

    add_index :lodge_closures, [ :lodge_id, :bed_id, :date ], unique: true,
              name: "index_lodge_closures_on_lodge_and_bed_and_date"
    add_index :lodge_closures, :bed_id
    add_foreign_key :lodge_closures, :lodges
    add_foreign_key :lodge_closures, :beds
    change_column_null :lodge_closures, :lodge_id, false
  end
end
