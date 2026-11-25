# frozen_string_literal: true

module Activities
  module Workflow
    # Answers a reviewer's revise: ends the revised approval and creates the agent step's attempt that carries the
    # instruction, in one transaction. A retried activity finds the attempt it already created.
    class StartRevisionActivity < ::Activities::Base
      def execute(input)
        approval = StepRun.find(input["approval_step_run_id"])
        producer = Step.find(input["producer_step_id"])

        revision = approval.with_lock do
          approval.mark_completed! if approval.waiting_input?
          StepRun.where(revision_of_step_run_id: approval.id).order(:id).first ||
            StepRun.next_attempt!(workflow_run: approval.workflow_run, step: producer, revision_of: approval)
        end

        { "step_run_id" => revision.id }
      end
    end
  end
end
