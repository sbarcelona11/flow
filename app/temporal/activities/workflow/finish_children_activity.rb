# frozen_string_literal: true

module Activities
  module Workflow
    class FinishChildrenActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        ::Workflows::ChildRuns.finish(step_run, stopped: input["stopped"])
      end
    end
  end
end
