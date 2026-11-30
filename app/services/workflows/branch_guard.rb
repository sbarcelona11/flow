# frozen_string_literal: true

module Workflows
  # The second line behind CheckSkipActivity: every activity that starts or opens a step asks this
  # first, so a step on a branch not taken stays unstarted even when the skip check itself failed
  # and the skip policy let the step through. It does not rescue: a database error raises, the
  # activity fails and the step does not run.
  module BranchGuard
    module_function

    def reason(step_run)
      Branches.for_run(step_run.workflow_run).reason(step_run.step_id)
    end
  end
end
