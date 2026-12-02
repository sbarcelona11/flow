# frozen_string_literal: true

module Workflows
  # The activity-level line behind a stop. A run that was cancelled, or told to stop, must not begin external work, even when
  # its row was cancelled after the workflow had already scheduled the activity (a child whose start was still in flight when
  # its parent stopped). It reads the database each time and is never rescued, so an error fails the activity and the step
  # does not start. A guarded activity answers with the refusal shape it already uses, never by raising: the workflow does not
  # rescue those activities, and a raise would end the execution failed. What ends a step (finish, cancel, status) does not ask.
  module RunGuard
    MESSAGE = "This run was cancelled, so the step was not started."

    module_function

    def stopped?(step_run) = WorkflowRun.find(step_run.workflow_run_id).stopped?

    # Marks the step cancelled and says so; nil when the run is not stopped.
    def refuse(step_run)
      return unless stopped?(step_run)

      step_run.with_lock { step_run.mark_cancelled!(MESSAGE) unless Actions::StepRunOutcome::TERMINAL_STATES.include?(step_run.state.to_s) }
      MESSAGE
    end
  end
end
