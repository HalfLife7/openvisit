module Staff
  # Admin-only location management (guide 1.7). No destroy — locations get
  # referenced by appointments; removal is a later problem.
  class LocationsController < BaseController
    before_action :require_admin
    before_action :set_location, only: %i[ edit update ]

    def index
      @locations = Location.order(:name)
    end

    def new
      @location = Location.new
    end

    def create
      @location = Location.new(location_params)
      if @location.save
        redirect_to locations_path, notice: "#{@location.name} was created."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @location.update(location_params)
        redirect_to locations_path, notice: "#{@location.name} was updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    private

    def set_location
      @location = Location.find(params[:id])
    end

    def location_params
      params.expect(location: %i[ name time_zone ])
    end
  end
end
