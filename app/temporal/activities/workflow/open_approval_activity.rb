# frozen_string_literal: true

module Activities
  module Workflow
    class OpenApprovalActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        config = input["kind_config"] || step_run.step.kind_config
        timeout = config["timeout_seconds"]
        return invalid_timeout(step_run) unless timeout.is_a?(Integer) && timeout.positive?

        opened = step_run.with_lock { open_approval(step_run, config) }
        reviewers = config["reviewers"].present?
        if opened && reviewers && config["notify"] != false
          Approvals::Notifier.opened(step_run, timeout_seconds: timeout, on_timeout: config["on_timeout"])
        end

        { "timeout_seconds" => timeout, "on_timeout" => config["on_timeout"] }
      end

      private

      def open_approval(step_run, config)
        return false unless step_run.pending?

        step_run.mark_awaiting_approval!
        if config["reviewers"].present?
          step_run.update!(reviewer_user_ids: Approvals::Deciders.resolve(step_run.workflow_run.project, config["reviewers"]))
        end
        true
      end

      def invalid_timeout(step_run)
        message = "Approval step has no valid timeout"
        step_run.with_lock do
          step_run.mark_failed!(message, error_category: :approval_invalid_config) if step_run.pending? || step_run.waiting_input?
        end
        { "error" => message }
      end
    end
  end
end
