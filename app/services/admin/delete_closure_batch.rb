module Admin
  # Removes every row in one closure batch (architecture/13 section 14.2).
  # Releasing capacity cannot create a booking conflict, so no lodge lock is
  # needed.
  class DeleteClosureBatch
    def initialize(batch_id)
      @batch_id = batch_id.to_s
    end

    attr_reader :batch_id

    # @return [Integer] rows deleted
    def call
      return 0 if batch_id.blank?

      deleted = LodgeClosure.where(closure_batch_id: batch_id).delete_all
      return deleted if deleted.positive?

      # Legacy rows created before batches existed have no batch id. Allow
      # the index to delete one row by its own id as a fallback.
      LodgeClosure.where(id: batch_id).delete_all
    rescue ActiveRecord::StatementInvalid
      0
    end
  end
end
