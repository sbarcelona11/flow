# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class PrepareStepActivityContextTest < ActiveSupport::TestCase
      setup do
        company = create(:company)
        user = create(:user, company: company)
        project = create(:project, company: company, owner: user)
        @workflow = create(:workflow, scope: project)
        @run = create(:workflow_run, :running, project: project, workflow: @workflow, user: user)
        @step = create(:step, workflow: @workflow, instructions: "Report on {{port:when}} for {{port:who}}")
        @step.update_columns(port_bindings: { "when" => { "context" => "fired_at" }, "who" => { "literal" => "the board" } })
        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      test "a missing context key fails the step before a session starts" do
        step_run = create(:step_run, workflow_run: @run, step: @step)
        create(:sub_step, step: @step, name: "One", position: 1)

        result = run_activity(PrepareStepActivity, { "step_run_id" => step_run.id })

        assert result["failed"]
        assert_equal [ "the run's context has no value for fired_at" ], result["validation_errors"]
        assert_equal "failed", step_run.reload.state
        assert_includes step_run.error_message, "Context check failed"
        assert_equal 0, step_run.sub_step_runs.count
      end

      test "a context key the run has lets the step start" do
        @run.update!(shared_context: { "fired_at" => "2026-11-27T09:00:00Z" })
        step_run = create(:step_run, workflow_run: @run, step: @step)

        result = run_activity(PrepareStepActivity, { "step_run_id" => step_run.id })

        refute result["failed"]
      end

      test "a malformed binding fails the step with a known message instead of raising" do
        @step.update_columns(port_bindings: { "when" => "oops", "who" => { "literal" => "x" } })
        step_run = create(:step_run, workflow_run: @run, step: @step)

        result = run_activity(PrepareStepActivity, { "step_run_id" => step_run.id })

        assert result["failed"]
        assert_equal [ "port when has an invalid binding" ], result["validation_errors"]
      end

      test "a deleted sub-step that read a missing context key does not fail the step" do
        @step.update_columns(instructions: "Report for {{port:who}}")
        gone = create(:sub_step, step: @step, name: "Old", position: 1, instructions: "On {{port:when}}")
        gone.soft_delete!
        step_run = create(:step_run, workflow_run: @run, step: @step)

        refute run_activity(PrepareStepActivity, { "step_run_id" => step_run.id })["failed"]
      end

      test "a legacy step with the same text is not checked" do
        @step.update_columns(port_bindings: nil)
        step_run = create(:step_run, workflow_run: @run, step: @step)

        refute run_activity(PrepareStepActivity, { "step_run_id" => step_run.id })["failed"]
      end
    end
  end
end
