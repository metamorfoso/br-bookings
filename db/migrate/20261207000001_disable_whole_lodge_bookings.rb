# Whole-lodge bookings are parked until the whole-lodge admin slice ships
# (architecture/13-admin-ui-workflow-plan.md section 14.1).
#
# The public flow already hides the product when `allows_whole_target` is
# false, and `TargetResolver` refuses a crafted request. Seeds ship false,
# but existing rows may still say true, so this data migration turns every
# policy off.
#
# Re-enabling later is a deliberate policy change: set
# `allows_whole_target = true` on the policy for the date range that should
# offer it. This migration is irreversible on purpose; there is no reliable
# record of which policies were true before it ran.
class DisableWholeLodgeBookings < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      UPDATE policies
      SET allows_whole_target = FALSE,
          updated_at = CURRENT_TIMESTAMP
      WHERE allows_whole_target = TRUE
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
          "Set policies.allows_whole_target explicitly to re-enable whole-lodge bookings."
  end
end
