# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # Moves the chosen action steps to another version of their block, as one workflow version (C13). Answers the saved
        # workflow like the builder's Save, the refusals when the new version does not fit, or 409 for a stale base version.
        class StepUpgradesController < Workflows::ApplicationController
          requires_feature :workflow_action_steps
          STEP_IDS_LIMIT = 200

          def create
            result = Modules::StepUpgrade.new(
              workflow: current_workflow, step_ids: Array(params.require(:step_ids)).first(STEP_IDS_LIMIT), to_ref: params.require(:to_ref),
              actor: version_actor, base_version: params.require(:base_version)
            ).call
            return render(json: { refusals: result.refusals }, status: :unprocessable_content) unless result.ok?

            workflow = current_workflow.reload
            render json: {
              workflow: WorkflowResource.new(workflow).to_h,
              steps: workflow.steps.not_deleted.includes(:sub_steps, :resource_links).map { |step| StepResource.new(step).to_h },
              currentVersionNumber: workflow.current_version_number,
              issues: DataFlow::Check.for_workflow(workflow, project: current_project, **Triggers::OutputCatalog.check_options(workflow)).issues.map(&:as_json)
            }
          end
        end
      end
    end
  end
end
