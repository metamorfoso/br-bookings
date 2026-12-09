module Admin
  class BedsController < BaseController
    layout "admin"

    before_action :set_bed, only: %i[edit update destroy]

    def index
      @lodges = Lodge.order(:name)
      @lodge = Lodge.find_by(id: params[:lodge_id])
      @beds = Bed.includes(:lodge).order(:lodge_id, :kind, :label)
      @beds = @beds.where(lodge_id: @lodge.id) if @lodge
    end

    def new
      lodge = Lodge.find_by(id: params[:lodge_id]) || Lodge.order(:name).first

      if lodge.nil?
        redirect_to new_admin_lodge_path, alert: "Create a lodge before adding beds."
        return
      end

      @bed = Bed.new(lodge: lodge, kind: "bunk", capacity: Bed::DEFAULT_CAPACITY.fetch("bunk"), active: true)
    end

    def create
      @bed = Bed.new(bed_params)

      if @bed.save
        redirect_to admin_beds_path(lodge_id: @bed.lodge_id), notice: "Bed created."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @bed.update(bed_params)
        redirect_to admin_beds_path(lodge_id: @bed.lodge_id), notice: "Bed updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @bed.bed_assignments.exists?
        redirect_to admin_beds_path(lodge_id: @bed.lodge_id),
                    alert: "This bed has booking history. Deactivate it instead of deleting it."
      else
        @bed.destroy!
        redirect_to admin_beds_path(lodge_id: @bed.lodge_id), notice: "Bed deleted."
      end
    end

    private

    def set_bed
      @bed = Bed.find(params[:id])
    end

    def bed_params
      params.require(:bed).permit(:lodge_id, :kind, :label, :capacity, :active)
    end
  end
end
