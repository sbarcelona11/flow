# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class MarkStepSkippedActivityTest < ActiveSupport::TestCase
      setup do
        company = create(:company)
        user = create(:user, company: company)
        project = create(:project, company: company, owner: user)
        run = create(:workflow_run, :running, project: project, workflow: create(:workflow, scope: project), user: user)
        @step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: run.workflow))
      end

      test "a step that was running is marked skipped with its reason" do
        result = run_activity(MarkStepSkippedActivity, { "step_run_id" => @step_run.id, "reason" => "Skipped after failure" })

        assert_equal "skipped", result["state"]
        assert_equal "Skipped after failure", @step_run.reload.skip_reason
      end

      test "a step the stop already cancelled stays cancelled" do
        @step_run.update_columns(state: "cancelled")

        result = run_activity(MarkStepSkippedActivity, { "step_run_id" => @step_run.id, "reason" => "Skipped after failure" })

        assert_equal "cancelled", result["state"]
        assert_equal "cancelled", @step_run.reload.state
        assert_nil @step_run.skip_reason
      end
    end
  end
end
