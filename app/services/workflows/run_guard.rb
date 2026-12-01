# frozen_string_literal: true

module Workflows
  # The activity-level line behind a stop. A run that was cancelled, or told to stop, must not begin external work, even when
  # its row was cancelled after the workflow had already scheduled the activity (a child whose start was still in flight when
  # its parent stopped). Read from the database each time and never rescued: an error fails the activity, so the step does not
  # start. What ends a step (finish, cancel, status) does not ask.
  module RunGuard
    MESSAGE = "This run was cancelled, so the step was not started."

    module_function

    def stopped?(step_run) = WorkflowRun.find(step_run.workflow_run_id).stopped?

    def refuse!(step_run)
      return unless stopped?(step_run)

      raise Temporalio::Error::ApplicationError.new(MESSAGE, type: "RunStopped", non_retryable: true,
                                                    category: TemporalExceptions::BENIGN)
    end
  end
end
