class RemovePartySizeFromBookings < ActiveRecord::Migration[8.1]
  def change
    remove_column :bookings, :party_size, :integer
  end
end
