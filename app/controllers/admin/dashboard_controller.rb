module Admin
  class DashboardController < BaseController
    layout "admin"

    def show
      @dashboard = Admin::Dashboard.new
    end
  end
end
