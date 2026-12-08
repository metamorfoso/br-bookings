module Admin
  class DaySheetController < BaseController
    layout "admin"

    def show
      @date = parsed_date
      @lodges = Lodge.order(:name)
      @lodge = Lodge.find_by(id: params[:lodge_id]) if params[:lodge_id].present?

      bookings = Booking.where(status: :confirmed).includes(:lodge)
      bookings = bookings.where(lodge_id: @lodge.id) if @lodge

      @arrivals = bookings.where(start_date: @date).order(:created_at)
      @departures = bookings.where(end_date: @date).order(:created_at)
      @in_house = bookings.where(start_date: ...@date).where(end_date: (@date + 1)..).order(:start_date)
    end

    private

    def parsed_date
      return Time.zone.today if params[:date].blank?

      Date.iso8601(params[:date].to_s)
    rescue Date::Error, TypeError
      Time.zone.today
    end
  end
end
