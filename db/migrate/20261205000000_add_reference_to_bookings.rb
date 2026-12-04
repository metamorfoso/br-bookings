class AddReferenceToBookings < ActiveRecord::Migration[8.1]
  def up
    add_column :bookings, :reference, :string

    say_with_time "Backfilling booking references" do
      Booking.reset_column_information
      Booking.find_each do |booking|
        booking.update_columns(reference: unique_reference)
      end
    end

    change_column_null :bookings, :reference, false
    add_index :bookings, :reference, unique: true
  end

  def down
    remove_index :bookings, :reference
    remove_column :bookings, :reference
  end

  private

  def unique_reference
    loop do
      candidate = BookingReference.generate
      return candidate unless Booking.exists?(reference: candidate)
    end
  end
end
