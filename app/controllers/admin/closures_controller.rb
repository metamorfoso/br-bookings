module Admin
  class ClosuresController < BaseController
    layout "admin"

    def index
      @lodges = Lodge.order(:name)
      @lodge = Lodge.find_by(id: params[:lodge_id])
      @batches = Admin::ClosureBatches.new(params).call
    end

    def new
      @lodges = Lodge.order(:name)
      return render_empty if @lodges.empty?

      @lodge = Lodge.find_by(id: params[:lodge_id]) || @lodges.first
      @scope = ClosurePlanner::SCOPES.include?(params[:scope].to_s) ? params[:scope].to_s : "whole_lodge"
      @first_night = params[:first_night]
      @last_night = params[:last_night]
      @bed_kind = params[:bed_kind]
      @count = params[:count]
      @room_id = params[:room_id]
      @rooms = @lodge.rooms.order(:name)
      @reason = params[:reason].presence || "maintenance"
      @notes = params[:notes]
      @plan = build_plan
    end

    def create
      result = Admin::CreateClosureBatch.new(
        lodge: Lodge.find(closure_params[:lodge_id]),
        admin: current_admin,
        scope: closure_params[:scope],
        bed_kind: closure_params[:bed_kind],
        count: closure_params[:count],
        room_id: closure_params[:room_id],
        first_night: closure_params[:first_night],
        last_night: closure_params[:last_night],
        reason: closure_params[:reason],
        notes: closure_params[:notes]
      ).call

      if result.created.positive?
        redirect_to admin_closures_path(lodge_id: closure_params[:lodge_id]),
                    notice: "Blocked #{result.created} night#{'s' unless result.created == 1}" \
                            "#{" (#{result.skipped} already closed)" if result.skipped.positive?}."
      else
        redirect_to admin_closures_path(lodge_id: closure_params[:lodge_id]),
                    alert: "Those dates were already closed. Nothing changed."
      end
    rescue Admin::ClosureError => e
      prepare_form_from_params
      flash.now[:alert] = e.message
      render :new, status: :unprocessable_entity
    end

    def destroy
      Admin::DeleteClosureBatch.new(params[:id]).call
      redirect_to admin_closures_path(lodge_id: params[:lodge_id]), notice: "Closure reopened."
    end

    private

    def closure_params
      params.permit(:lodge_id, :scope, :bed_kind, :count, :room_id, :first_night,
                    :last_night, :reason, :notes)
    end

    def prepare_form_from_params
      @lodges = Lodge.order(:name)
      @lodge = Lodge.find_by(id: closure_params[:lodge_id]) || @lodges.first
      @scope = closure_params[:scope].presence || "whole_lodge"
      @first_night = closure_params[:first_night]
      @last_night = closure_params[:last_night]
      @bed_kind = closure_params[:bed_kind]
      @count = closure_params[:count]
      @room_id = closure_params[:room_id]
      @rooms = @lodge&.rooms&.order(:name) || []
      @reason = closure_params[:reason].presence || "maintenance"
      @notes = closure_params[:notes]
      @plan = build_plan
    end

    def build_plan
      return nil if @lodge.nil?
      return nil if @first_night.blank? && @last_night.blank?

      Admin::ClosurePlanner.new(
        lodge: @lodge,
        scope: @scope,
        first_night: @first_night,
        last_night: @last_night,
        bed_kind: @bed_kind,
        count: @count,
        room_id: @room_id
      ).call
    end

    def render_empty
      render :empty
    end
  end
end
