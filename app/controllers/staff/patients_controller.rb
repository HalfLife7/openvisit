module Staff
  # The patient roster (guide 2.5) — the first controller over real PHI.
  # All staff roles manage it (reception runs the front desk); only restore
  # is admin-gated. Every action records an audit event (guide 2.6), and
  # metadata never carries PHI — field names and counts only.
  class PatientsController < BaseController
    before_action :require_admin, only: :restore
    before_action :set_patient, only: :show
    before_action :set_active_patient, only: %i[ edit update destroy ]
    before_action :set_deleted_patient, only: :restore

    def index
      @patients = roster.first(50)
      # A plain browse is a listing of patient names too — same trace as a
      # search. Never the query string: a name is PHI.
      Audit.record(actor: Current.user, action: "patient.searched",
                   metadata: { result_count: @patients.length })
    end

    def show
      Audit.record(actor: Current.user, action: "patient.viewed", subject: @patient)
    end

    def new
      @patient = Patient.new
    end

    def create
      @patient = Patient.new(patient_params)
      if @patient.save
        Audit.record(actor: Current.user, action: "patient.created", subject: @patient)
        redirect_to patients_path, notice: "#{@patient.full_name} was added."
      else
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      if @patient.update(patient_params)
        Audit.record(actor: Current.user, action: "patient.updated", subject: @patient,
                     metadata: { changed: @patient.previous_changes.keys - %w[ updated_at ] })
        redirect_to patients_path, notice: "#{@patient.full_name} was updated."
      else
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      @patient.soft_delete!
      Audit.record(actor: Current.user, action: "patient.soft_deleted", subject: @patient)
      redirect_to patients_path, notice: "#{@patient.full_name} was removed."
    end

    def restore
      @patient.restore!
      Audit.record(actor: Current.user, action: "patient.restored", subject: @patient)
      redirect_to patients_path, notice: "#{@patient.full_name} was restored."
    end

    private

    # Each finder states its action's precondition; out of scope means 404.
    # show alone spans both states — soft-deleted charts render the removed
    # banner and the restore button.
    def set_patient
      @patient = Patient.find(params[:id])
    end

    # Mutations apply only to active patients. This also keeps a re-destroy
    # from rewriting the deleted_at the audit trail anchors to.
    def set_active_patient
      @patient = Patient.active.find(params[:id])
    end

    def set_deleted_patient
      @patient = Patient.deleted.find(params[:id])
    end

    def roster
      if params[:q].present?
        Patient.search(params[:q])
      else
        # In-memory sort, same reason search filters in memory: SQL ORDER BY
        # on an encrypted column orders ciphertext.
        Patient.active.sort_by { |p| [ p.last_name.downcase, p.first_name.downcase ] }
      end
    end

    def patient_params
      params.expect(patient: %i[ first_name last_name date_of_birth email phone address health_card_number ])
    end
  end
end
