class AddDescriptionToRooms < ActiveRecord::Migration[8.1]
  def change
    add_column :rooms, :description, :text
  end
end
