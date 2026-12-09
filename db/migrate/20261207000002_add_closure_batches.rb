# Closure batches group the per-night rows an admin creates together, so a
# 3-bunk, 7-night block is one object to undo or edit (architecture/13
# section 14.2). `created_by_admin_id` records who blocked the dates.
#
# The existing unique index on (lodge_id, bed_id, date) treats NULL bed_id
# values as distinct, so it does not stop duplicate whole-lodge rows. The
# partial index below does.
class AddClosureBatches < ActiveRecord::Migration[8.1]
  def change
    add_column :lodge_closures, :closure_batch_id, :uuid
    add_column :lodge_closures, :created_by_admin_id, :uuid

    add_index :lodge_closures, :closure_batch_id
    add_index :lodge_closures, :created_by_admin_id
    add_foreign_key :lodge_closures, :admin_users, column: :created_by_admin_id

    add_index :lodge_closures, %i[lodge_id date],
              unique: true,
              where: "bed_id IS NULL",
              name: "index_lodge_closures_on_whole_lodge_night"
  end
end
