module Staff
  # Admin-only service catalogue (guide 3.4). Services are not patient data —
  # no Audit.record here; the audit convention covers patient data only, so
  # don't cargo-cult audit calls onto every controller.
  class ServicesController < BaseController
    before_action :require_admin
    before_action :set_service, only: %i[ show edit update destroy ]

    def index
      @services = Service.active.order(:name)
    end

    def show
      # Bookable candidates are admin + practitioner roles (bookability
      # itself becomes Resource-based in Step 4; the clinic owner is an
      # admin — decision record). Reception never appears.
      @candidates = User.active.where(role: %w[ admin practitioner ]).order(:email_address)
      @overrides = @service.practitioner_services.index_by(&:user_id)
    end

    def new
      @service = Service.new
    end

    def create
      @service = Service.new(service_params)
      if @service.save
        redirect_to services_path, notice: "#{@service.name} was created."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @service.update(service_params)
        redirect_to services_path, notice: "#{@service.name} was updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    # Soft delete — once appointments exist (Step 5) they snapshot duration
    # and price, so retiring a service never corrupts booked history. Guard
    # is warn-only in Phase 1; there is no restore.
    def destroy
      @service.update!(deleted_at: Time.current)
      redirect_to services_path, notice: "#{@service.name} was retired."
    end

    private

    # Retired services are out of the catalogue entirely — every member
    # action is active-only, out of scope means 404.
    def set_service
      @service = Service.active.find(params[:id])
    end

    def service_params
      params.expect(service: %i[ name duration_minutes buffer_minutes price_cents
                                 online_bookable min_lead_time_minutes booking_horizon_days
                                 cancellation_window_hours slot_granularity_minutes ])
    end
  end
end
