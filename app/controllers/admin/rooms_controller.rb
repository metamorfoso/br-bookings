module Admin
  class RoomsController < BaseController
    layout "admin"

    before_action :set_room, only: %i[edit update destroy]

    def index
      @lodges = Lodge.order(:name)
      @lodge = Lodge.find_by(id: params[:lodge_id])
      @rooms = Room.includes(:lodge).order(:lodge_id, :name)
      @rooms = @rooms.where(lodge_id: @lodge.id) if @lodge
    end

    def new
      lodge = Lodge.find_by(id: params[:lodge_id]) || Lodge.order(:name).first

      if lodge.nil?
        redirect_to new_admin_lodge_path, alert: "Create a lodge before adding rooms."
        return
      end

      @room = Room.new(lodge: lodge, active: true)
    end

    def create
      @room = Room.new(room_params)

      if @room.save
        redirect_to admin_rooms_path(lodge_id: @room.lodge_id), notice: "Room created."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @room.update(room_params)
        redirect_to admin_rooms_path(lodge_id: @room.lodge_id), notice: "Room updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @room.room_assignments.exists?
        redirect_to admin_rooms_path(lodge_id: @room.lodge_id),
                    alert: "This room has booking history. Deactivate it instead of deleting it."
      else
        @room.destroy!
        redirect_to admin_rooms_path(lodge_id: @room.lodge_id), notice: "Room deleted."
      end
    end

    private

    def set_room
      @room = Room.find(params[:id])
    end

    def room_params
      params.require(:room).permit(:lodge_id, :name, :description, :active)
    end
  end
end
