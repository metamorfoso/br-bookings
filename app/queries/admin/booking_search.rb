module Admin
  # Read-only booking search for the admin index (architecture/13
  # section 4.3). Drafts never appear: they are pre-booking form state.
  class BookingSearch
    SCOPES = {
      "upcoming" => "Upcoming",
      "awaiting_payment" => "Awaiting payment",
      "confirmed" => "Confirmed",
      "completed" => "Completed",
      "cancelled" => "Cancelled",
      "abandoned" => "Abandoned",
      "all" => "All"
    }.freeze

    attr_reader :params

    def initialize(params)
      @params = params
    end

    def scope
      SCOPES.key?(params[:scope].to_s) ? params[:scope].to_s : "upcoming"
    end

    def call
      relation = Booking.where.not(status: :draft).includes(:lodge)

      relation = apply_scope(relation)
      relation = apply_filters(relation)
      order(relation)
    end

    def page
      [ params[:page].to_i, 1 ].max
    end

    def per_page
      50
    end

    private

    def apply_scope(relation)
      case scope
      when "upcoming"
        relation.where(status: %i[pending_payment confirmed])
                .where(end_date: Time.zone.today..)
      when "awaiting_payment"
        relation.where(status: :pending_payment)
      when "confirmed"
        relation.where(status: :confirmed)
      when "completed"
        relation.where(status: :completed)
      when "cancelled"
        relation.where(status: :cancelled)
      when "abandoned"
        relation.where(status: :abandoned)
      else
        relation
      end
    end

    def apply_filters(relation)
      relation = relation.where(lodge_id: params[:lodge_id]) if params[:lodge_id].present?
      relation = relation.where(status: params[:status]) if Booking.statuses.key?(params[:status].to_s)
      relation = relation.where(start_date: parse_date(params[:from])..) if parse_date(params[:from])
      relation = relation.where(start_date: ..parse_date(params[:to])) if parse_date(params[:to])

      q = params[:q].to_s.strip
      if q.present?
        pattern = "%#{Booking.sanitize_sql_like(q)}%"
        relation = relation.where(
          "bookings.reference ILIKE :q OR bookings.contact_name ILIKE :q " \
          "OR bookings.contact_email ILIKE :q OR bookings.contact_phone ILIKE :q",
          q: pattern
        )
      end

      relation
    end

    def order(relation)
      if scope == "upcoming" || scope == "awaiting_payment"
        relation.order(start_date: :asc, created_at: :asc)
      else
        relation.order(created_at: :desc)
      end
    end

    def parse_date(value)
      return nil if value.blank?

      Date.iso8601(value.to_s)
    rescue Date::Error, TypeError
      nil
    end
  end
end
