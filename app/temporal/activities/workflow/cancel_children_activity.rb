# frozen_string_literal: true

module Activities
  module Workflow
    class CancelChildrenActivity < ::Activities::Base
      def execute(input)
        step_run = StepRun.find(input["step_run_id"])
        { "cancelled" => ::Workflows::ChildRuns.cancel_running(step_run, input["reason"]) }
      end
    end
  end
end
