module Admin
  class PricingTablesController < BaseController
    layout "admin"

    before_action :set_table, only: %i[edit update destroy]

    def index
      @tables = PricingTable.order(valid_from: :desc, name: :asc)
    end

    def new
      @table = PricingTable.new(scope_kind: "lodge", valid_from: Time.zone.today, active: true)
      load_options
    end

    def create
      @table = PricingTable.new
      assign(@table, table_params)

      if @table.save
        redirect_to admin_pricing_tables_path, notice: "Rate table created."
      else
        load_options
        render :new, status: :unprocessable_entity
      end
    end

    def edit
      load_options
    end

    def update
      assign(@table, table_params)

      if @table.save
        redirect_to admin_pricing_tables_path, notice: "Rate table updated."
      else
        load_options
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      @table.destroy!
      redirect_to admin_pricing_tables_path, notice: "Rate table deleted."
    end

    private

    def set_table
      @table = PricingTable.find(params[:id])
    end

    def load_options
      @lodges = Lodge.order(:name)
      @rooms = Room.includes(:lodge).order("lodges.name", :name).joins(:lodge)
      @accommodation_types = AccommodationType.order(:label)
    end

    def table_params
      params.require(:pricing_table).permit(
        :name, :scope, :valid_from, :valid_to, :active, :notes,
        :bed_weekday, :bed_saturday, :room_weekday, :room_saturday,
        :lodge_weekday, :lodge_saturday
      )
    end

    def assign(table, attributes)
      scope_kind, scope_id = attributes[:scope].to_s.split(":", 2)
      table.scope_kind = scope_kind if scope_kind.present?
      table.scope_id = scope_id if scope_id.present?
      table.name = attributes[:name]
      table.valid_from = attributes[:valid_from]
      table.valid_to = attributes[:valid_to]
      table.active = attributes[:active]
      table.notes = attributes[:notes]
      table.cells = cells_from(attributes)
    end

    def cells_from(attributes)
      {
        "bed" => {
          "weekday" => attributes[:bed_weekday].presence,
          "saturday" => attributes[:bed_saturday].presence
        }.compact,
        "room" => {
          "weekday" => attributes[:room_weekday].presence,
          "saturday" => attributes[:room_saturday].presence
        }.compact,
        "lodge" => {
          "weekday" => attributes[:lodge_weekday].presence,
          "saturday" => attributes[:lodge_saturday].presence
        }.compact
      }.reject { |_basis, rates| rates.empty? }
    end
  end
end
