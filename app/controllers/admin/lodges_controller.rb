module Admin
  class LodgesController < BaseController
    layout "admin"

    before_action :set_lodge, only: %i[edit update destroy]

    def index
      @lodges = Lodge.order(:name)
    end

    def new
      @lodge = Lodge.new(active: true)
    end

    def create
      @lodge = Lodge.new(lodge_params)

      if @lodge.save
        redirect_to admin_lodges_path, notice: "Lodge created."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @lodge.update(lodge_params)
        redirect_to admin_lodges_path, notice: "Lodge updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @lodge.beds.exists? || @lodge.rooms.exists? || Booking.where(lodge_id: @lodge.id).exists?
        redirect_to admin_lodges_path,
                    alert: "This lodge has rooms, beds or bookings. Deactivate it instead of deleting it."
      else
        @lodge.destroy!
        redirect_to admin_lodges_path, notice: "Lodge deleted."
      end
    end

    private

    def set_lodge
      @lodge = Lodge.find(params[:id])
    end

    def lodge_params
      params.require(:lodge).permit(
        :name, :description, :street, :city, :postcode, :region, :country,
        :contact_name, :contact_phone, :contact_email, :active
      )
    end
  end
end
