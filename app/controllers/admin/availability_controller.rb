module Admin
  class AvailabilityController < BaseController
    layout "admin"

    def index
      load_lodges
      return render_empty if @lodges.empty?

      @lodge = selected_lodge
      return render_empty if @lodge.nil?

      @month = parsed_month
      @grid = Admin::AvailabilityGrid.new(lodge: @lodge, month: @month)
    end

    def show
      load_lodges
      @lodge = selected_lodge
      return render_empty if @lodge.nil?

      @date = parsed_date
      @month = @date.beginning_of_month
      @grid = Admin::AvailabilityGrid.new(lodge: @lodge, month: @month)
      @day = @grid.days.find { |day| day.date == @date }
      @assignments = BedAssignment.where(bed_id: @lodge.beds.active.select(:id), night_date: @date)
                                  .includes(:booking, :bed)
                                  .order(:bed_id)
      @room_assignments = RoomAssignment.where(room_id: @lodge.rooms.active.select(:id), night_date: @date)
                                        .includes(:booking, :room)
                                        .order(:room_id)
      @closures = LodgeClosure.where(lodge_id: @lodge.id, date: @date).includes(:bed, :room)
    end

    private

    def load_lodges
      @lodges = Lodge.order(:name)
    end

    def selected_lodge
      Lodge.find_by(id: params[:lodge_id]) || @lodges.first
    end

    def parsed_month
      return Date.current.beginning_of_month if params[:month].blank?

      Date.strptime("#{params[:month]}-01", "%Y-%m-%d").beginning_of_month
    rescue Date::Error, TypeError
      Date.current.beginning_of_month
    end

    def parsed_date
      return Date.current if params[:id].blank?

      Date.iso8601(params[:id].to_s)
    rescue Date::Error, TypeError
      Date.current
    end

    def render_empty
      render :empty
    end
  end
end
