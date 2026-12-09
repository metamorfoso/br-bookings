module Admin
  class BookingEventsController < BaseController
    layout "admin"
    PER_PAGE = 50

    def index
      relation = BookingEvent.ordered.reverse_order.includes(:booking)

      if BookingEvent.event_types.key?(params[:event_type].to_s)
        relation = relation.where(event_type: params[:event_type])
      end
      if BookingEvent.actor_kinds.key?(params[:actor_kind].to_s)
        relation = relation.where(actor_kind: params[:actor_kind])
      end

      q = params[:q].to_s.strip
      if q.present?
        pattern = "%#{BookingEvent.sanitize_sql_like(q)}%"
        relation = relation.joins(:booking).where("bookings.reference ILIKE ?", pattern)
      end

      @total = relation.count
      @page = [ params[:page].to_i, 1 ].max
      @events = relation.limit(PER_PAGE).offset((@page - 1) * PER_PAGE)
      @event_types = BookingEvent.event_types.keys
      @actor_kinds = BookingEvent.actor_kinds.keys
    end
  end
end
