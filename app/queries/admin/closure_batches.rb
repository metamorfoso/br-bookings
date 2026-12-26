module Admin
  # Groups LodgeClosure rows into the batches the admin created, for the
  # closure index (architecture/13 section 14.2).
  class ClosureBatches
    Batch = Struct.new(
      :batch_id, :lodge, :first_night, :last_night, :nights, :whole_lodge,
      :bed_labels, :bed_count, :room_labels, :room_count, :reason, :notes, :created_by, :created_at,
      :row_count,
      keyword_init: true
    )

    attr_reader :params

    def initialize(params)
      @params = params
    end

    def call
      rows = LodgeClosure.includes(:lodge, :bed, :room, :created_by_admin)
                         .order(:lodge_id, :date, :bed_id)

      if params[:lodge_id].present?
        rows = rows.where(lodge_id: params[:lodge_id])
      end

      rows.group_by { |row| row.closure_batch_id.presence || "row-#{row.id}" }
          .map { |batch_id, batch_rows| build_batch(batch_id, batch_rows) }
          .sort_by { |batch| [ batch.last_night, batch.created_at ] }
          .reverse
          .first(200)
    end

    private

    def build_batch(batch_id, rows)
      nights = rows.map(&:date).uniq.sort
      whole_lodge = rows.any?(&:whole_lodge?)
      beds = rows.filter_map(&:bed).uniq
      rooms = rows.filter_map(&:room).uniq
      first_row = rows.first

      Batch.new(
        batch_id: batch_id,
        lodge: first_row.lodge,
        first_night: nights.first,
        last_night: nights.last,
        nights: nights.size,
        whole_lodge: whole_lodge,
        bed_labels: beds.map { |bed| bed.label.presence || bed.kind.humanize }.sort,
        bed_count: beds.size,
        room_labels: rooms.map(&:name).sort,
        room_count: rooms.size,
        reason: first_row.reason,
        notes: first_row.notes,
        created_by: first_row.created_by_admin,
        created_at: first_row.created_at,
        row_count: rows.size
      )
    end
  end
end
