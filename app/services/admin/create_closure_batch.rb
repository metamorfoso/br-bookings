module Admin
  # Writes one closure batch under the same lodge lock as BookingSubmitter
  # (architecture/13 section 14.2). A batch is one or more nights for the
  # whole lodge, or N beds of one kind for a range.
  class CreateClosureBatch
    Result = Struct.new(:batch_id, :plan, :created, :skipped, keyword_init: true)

    def initialize(lodge:, admin:, scope:, first_night:, last_night:,
                   bed_kind: nil, count: nil, reason:, notes: nil)
      @lodge = lodge
      @admin = admin
      @scope = scope
      @first_night = first_night
      @last_night = last_night
      @bed_kind = bed_kind
      @count = count
      @reason = reason
      @notes = notes
    end

    attr_reader :lodge, :admin, :scope, :first_night, :last_night,
                :bed_kind, :count, :reason, :notes

    def call
      raise ClosureError, "Choose a reason." unless LodgeClosure.reasons.key?(reason.to_s)

      result = nil

      # The lock is transaction-scoped, so it needs a transaction even when
      # this runs outside an outer one (the admin controller does).
      Booking.transaction do
        Booking.with_advisory_lock!("lodge:#{lodge.id}", transaction: true) do
          plan = planner.call
          raise ClosureError, plan.error unless plan.valid?

          batch_id = SecureRandom.uuid
          created = 0
          skipped = 0

          if plan.whole_lodge?
            plan.nights.each do |night|
              if existing_closure?(night, nil)
                skipped += 1
              else
                create_closure!(batch_id, night, nil)
                created += 1
              end
            end
          else
            plan.beds.each do |bed|
              plan.nights.each do |night|
                if existing_closure?(night, bed.id)
                  skipped += 1
                else
                  create_closure!(batch_id, night, bed.id)
                  created += 1
                end
              end
            end
          end

          result = Result.new(batch_id: batch_id, plan: plan, created: created, skipped: skipped)
        end
      end

      result
    end

    private

    def planner
      ClosurePlanner.new(
        lodge: lodge, scope: scope, first_night: first_night, last_night: last_night,
        bed_kind: bed_kind, count: count
      )
    end

    def existing_closure?(night, bed_id)
      LodgeClosure.where(lodge_id: lodge.id, date: night, bed_id: bed_id).exists?
    end

    def create_closure!(batch_id, night, bed_id)
      LodgeClosure.create!(
        lodge: lodge,
        bed_id: bed_id,
        date: night,
        reason: reason,
        notes: notes.presence,
        closure_batch_id: batch_id,
        created_by_admin: admin
      )
    end
  end
end
