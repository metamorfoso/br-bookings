module Admin
  # The per-lodge policy switches (architecture/13 section 4.11). Whole
  # lodge stays off for this slice, so the form does not expose it and the
  # controller forces it false.
  class PoliciesController < BaseController
    layout "admin"

    before_action :set_policy, only: %i[edit update]

    def index
      @lodges = Lodge.order(:name)
      @policies = Policy.where(target_kind: "lodge").index_by(&:target_id)
    end

    def new
      lodge = Lodge.find_by(id: params[:lodge_id])
      return redirect_to admin_policies_path, alert: "Choose a lodge first." if lodge.nil?

      @policy = Policy.new(
        target_kind: "lodge",
        target_id: lodge.id,
        allows_bed_target: true,
        allows_room_target: false,
        allows_whole_target: false,
        valid_from: Time.zone.today,
        active: true
      )
      load_form_options
    end

    def create
      @policy = Policy.new(policy_params)
      @policy.target_kind = "lodge"
      @policy.allows_whole_target = false

      if @policy.save
        redirect_to admin_policies_path, notice: "Policy created."
      else
        load_form_options
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      load_form_options
    end

    def update
      attributes = policy_params.to_h
      attributes[:allows_whole_target] = false

      if @policy.update(attributes)
        redirect_to admin_policies_path, notice: "Policy updated."
      else
        load_form_options
        render :edit, status: :unprocessable_entity
      end
    end

    private

    def set_policy
      @policy = Policy.find(params[:id])
    end

    def load_form_options
      @lodges = Lodge.order(:name)
      @pricing_tables = PricingTable.order(:name)
    end

    def policy_params
      params.require(:policy).permit(
        :target_id, :allows_bed_target, :allows_room_target, :pricing_table_id,
        :valid_from, :valid_to, :active
      )
    end
  end
end
