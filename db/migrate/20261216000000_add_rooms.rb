# Groups a lodge's individual bookable rooms. A room's internal beds are
# not modelled: the room is the bookable unit and carries its own price.
class AddRooms < ActiveRecord::Migration[8.1]
  def change
    create_table :rooms, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :lodge, null: false, type: :uuid, foreign_key: true
      t.string :name, null: false
      t.boolean :active, null: false, default: true
      t.timestamps
    end

    add_index :rooms, [ :lodge_id, :active ]
    add_index :rooms, [ :lodge_id, :name ], unique: true

    create_table :room_assignments, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.references :booking, null: false, type: :uuid, foreign_key: true
      t.references :room, null: false, type: :uuid, foreign_key: true
      t.date :night_date, null: false
      t.timestamps
    end

    add_index :room_assignments, [ :room_id, :night_date ], unique: true
    add_index :room_assignments, :night_date

    add_reference :bookings, :room, type: :uuid, foreign_key: true
    add_check_constraint :bookings, "booking_kind <> 'room' OR room_id IS NOT NULL",
                         name: "bookings_room_booking_requires_room"
    add_check_constraint :bookings, "booking_kind = 'room' OR room_id IS NULL",
                         name: "bookings_non_room_booking_has_no_room"

    add_reference :lodge_closures, :room, type: :uuid, foreign_key: true
    add_check_constraint :lodge_closures, "NOT (bed_id IS NOT NULL AND room_id IS NOT NULL)",
                         name: "lodge_closures_single_target"
    add_index :lodge_closures, [ :lodge_id, :room_id, :date ], unique: true,
              where: "room_id IS NOT NULL", name: "index_lodge_closures_on_lodge_and_room_and_date"

    remove_index :lodge_closures, name: "index_lodge_closures_on_lodge_and_bed_and_date"
    add_index :lodge_closures, [ :lodge_id, :bed_id, :date ], unique: true,
              where: "bed_id IS NOT NULL", name: "index_lodge_closures_on_lodge_and_bed_and_date"

    remove_index :lodge_closures, name: "index_lodge_closures_on_whole_lodge_night"
    add_index :lodge_closures, %i[lodge_id date], unique: true,
              where: "bed_id IS NULL AND room_id IS NULL",
              name: "index_lodge_closures_on_whole_lodge_night"

    add_column :policies, :allows_room_target, :boolean, null: false, default: false
  end
end
