# frozen_string_literal: true

module Activities
  module Workflow
    class StartChildrenActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        ::Workflows::ChildRuns.start(step_run)
      end
    end
  end
end
