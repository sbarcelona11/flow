# frozen_string_literal: true

module Activities
  module Workflow
    class StartWaitActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        stopped = ::Workflows::RunGuard.refuse(step_run)
        return { "error" => stopped } if stopped

        branch_reason = ::Workflows::BranchGuard.reason(step_run)
        return refuse_dead_branch(step_run, branch_reason) if branch_reason

        config = input["kind_config"] || step_run.step.kind_config

        step_run.with_lock do
          next already_ended(step_run) if step_run.completed? || step_run.failed? || step_run.skipped? || step_run.cancelled?

          step_run.mark_running! if step_run.pending?
          wait_seconds(step_run, config)
        end
      end

      private

      def wait_seconds(step_run, config)
        delay = config["delay_seconds"]
        return wait(step_run, delay.seconds.from_now, delay) if delay.is_a?(Integer)

        key = config["until_context_key"]
        return fail_wait(step_run, "Wait step has neither a delay nor a shared context key") unless key.is_a?(String)

        time = parse_time(step_run.workflow_run.shared_context&.dig(*key.split(".")))
        return fail_wait(step_run, "Wait time not found: no ISO 8601 time at shared context key `#{key}`") unless time

        if time - Time.current > Step::CONTROL_STEP_MAX_SECONDS
          return fail_wait(step_run, "Wait time at shared context key `#{key}` is more than 6 days away")
        end

        wait(step_run, time, [ (time - Time.current).ceil, 0 ].max)
      end

      def wait(step_run, wait_until, seconds)
        step_run.update!(wait_until: wait_until)
        { "seconds" => seconds }
      end

      def fail_wait(step_run, message)
        step_run.mark_failed!(message, error_category: :wait_invalid_time)
        { "error" => message }
      end

      def refuse_dead_branch(step_run, reason)
        step_run.with_lock do
          step_run.mark_failed!(reason, error_category: :branch_not_taken) if step_run.pending? || step_run.running?
        end
        { "error" => reason }
      end

      def already_ended(step_run)
        return { "seconds" => 0 } unless step_run.failed?

        { "error" => step_run.error_message.presence || "Step run is already failed" }
      end

      def parse_time(value)
        Time.iso8601(value) if value.is_a?(String)
      rescue ArgumentError
        nil
      end
    end
  end
end
