# frozen_string_literal: true

module Activities
  module Workflow
    class ChildClosedActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        ::Workflows::ChildRuns.closed(step_run, input["child_run_id"])
      end
    end
  end
end
