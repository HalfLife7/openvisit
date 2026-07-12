module Staff
  # Admin-only per-practitioner overrides (guide 3.4), managed inline from
  # the service show page. Not patient data — no Audit.record (same
  # convention note as ServicesController).
  class PractitionerServicesController < BaseController
    before_action :require_admin

    def create
      @service = Service.active.find(params[:service_id])
      # Look the user up before building, scoped to booking_candidates: a
      # foreign, reception, or deactivated user_id must 404 the same as a
      # foreign service id — the show page never offers those users, and a
      # 422 would admit the id exists.
      user = User.booking_candidates.find(create_params[:user_id])
      @override = @service.practitioner_services.new(create_params.except(:user_id).merge(user:))
      if @override.save
        redirect_to service_path(@service), notice: "Override saved."
      else
        render_show_with_errors
      end
    end

    def update
      @override = PractitionerService.find(params[:id])
      @service = @override.service
      if @override.update(update_params)
        redirect_to service_path(@service), notice: "Override updated."
      else
        render_show_with_errors
      end
    end

    def destroy
      @override = PractitionerService.find(params[:id])
      @override.destroy!
      redirect_to service_path(@override.service), notice: "Override removed — service defaults apply."
    end

    private

    # Failure re-renders the service show page it was submitted from.
    def render_show_with_errors
      flash.now[:alert] = @override.errors.full_messages.to_sentence
      @candidates = User.booking_candidates.order(:email_address)
      # persisted only — a failed create sits unsaved on the association and
      # must render as the blank per-row form again, not as an edit form.
      @overrides = @service.practitioner_services.select(&:persisted?).index_by(&:user_id)
      render "staff/services/show", status: :unprocessable_entity
    end

    def create_params
      params.expect(practitioner_service: %i[ user_id duration_minutes price_dollars ])
    end

    # user_id is create-only — moving an override between users is a delete
    # and a re-create, not an edit.
    def update_params
      params.expect(practitioner_service: %i[ duration_minutes price_dollars ])
    end
  end
end
