# frozen_string_literal: true

module Activities
  module Workflow
    class OpenApprovalActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        stopped = ::Workflows::RunGuard.refuse(step_run)
        return { "error" => stopped } if stopped

        branch_reason = ::Workflows::BranchGuard.reason(step_run)
        return refuse_dead_branch(step_run, branch_reason) if branch_reason

        config = input["kind_config"] || step_run.step.kind_config
        timeout = config["timeout_seconds"]
        return invalid_timeout(step_run) unless timeout.is_a?(Integer) && timeout.positive?

        opened = step_run.with_lock { open_approval(step_run, frozen_config(step_run, config)) }
        named = frozen_config(step_run, config)
        if opened && named["reviewers"].present? && named["notify"] != false
          Approvals::Notifier.opened(step_run, timeout_seconds: timeout, on_timeout: config["on_timeout"])
        end

        { "timeout_seconds" => timeout, "on_timeout" => config["on_timeout"] }
      end

      private

      # The reviewers the step run recorded when it was made, which is what it was guarded by while
      # pending; the config the workflow passes covers step runs made before that was recorded.
      def frozen_config(step_run, config)
        recorded = step_run.approval_snapshot.to_h
        recorded["reviewers"].present? ? recorded : config
      end

      def open_approval(step_run, config)
        return false unless step_run.pending?

        step_run.mark_awaiting_approval!
        if config["reviewers"].present?
          step_run.update!(reviewer_user_ids: Approvals::Deciders.resolve(step_run.workflow_run.project, config["reviewers"]))
        end
        true
      end

      def refuse_dead_branch(step_run, reason)
        step_run.with_lock do
          step_run.mark_failed!(reason, error_category: :branch_not_taken) if step_run.pending? || step_run.waiting_input?
        end
        { "error" => reason }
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
