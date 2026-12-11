# Adds the member zero-credit tier to existing databases.
#
# `db:prepare` does not reseed an existing database, and the seeded
# `non_member` row is deliberately the empty [0, 0) range, so a member bed
# with no work-party credits has no tier to resolve against until this row
# exists. The empty range on `non_member` keeps a normal `covering(0)` lookup
# from finding the sentinel.
class AddZeroCreditMemberTier < ActiveRecord::Migration[8.1]
  CODE = "member_zero".freeze

  def up
    execute <<~SQL
      INSERT INTO member_discounts (
        id, code, display_name, description, min_credits, max_credits,
        percentage, priority, valid_from, valid_to, is_default, active,
        created_at, updated_at
      )
      SELECT
        gen_random_uuid(), #{connection.quote(CODE)}, 'Member, no work party',
        $$You're a member but have not claimed any work-party credits.$$,
        0, 1, 0, 0, DATE '2000-01-01', NULL, TRUE, TRUE,
        CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      WHERE NOT EXISTS (
        SELECT 1 FROM member_discounts WHERE code = #{connection.quote(CODE)}
      )
    SQL
  end

  def down
    execute <<~SQL
      DELETE FROM member_discounts WHERE code = #{connection.quote(CODE)}
    SQL
  end
end
