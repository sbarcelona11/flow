# frozen_string_literal: true

module Web
  module Company
    module Projects
      class WorkflowRunsPolicy < Web::Company::ApplicationPolicy
        def index? = project_accessible?
        def show? = project_accessible?
        def status? = project_accessible?
        def create? = project_writable?
        def cancel? = controllable?
        def approve_step? = controllable? || deciding_reviewer?
        def approve_items? = project_writable?
        def reject_step? = controllable? || deciding_reviewer?
        def revise_step? = controllable? || deciding_reviewer?
        def edit_output? = controllable? || deciding_reviewer?
        def retry_step? = controllable?
        def skip_step? = controllable? || deciding_reviewer?

        private

        # Steering a run is closed to everyone but its owner (and company
        # admins) — see WorkflowRun#controllable_by?. A run the params don't
        # name, or one this project doesn't own, is left to the controller's
        # own lookup to turn into a 404 rather than being masked as a denial.
        def controllable?
          return false unless project_writable?

          run = current_run
          run.nil? || run.controllable_by?(current_user)
        end

        # A reviewer named on a waiting approval of this run may reach the decision
        # actions; the service then checks the step run itself, so an agent step
        # still needs controllable_by?.
        def deciding_reviewer?
          project_writable? && current_run.present? && Approvals::Deciders.reviewer_on?(current_run, current_user)
        end

        def current_run
          return nil if context.params[:id].blank?

          @current_run ||= project&.workflow_runs&.find_by(id: context.params[:id])
        end
      end
    end
  end
end
