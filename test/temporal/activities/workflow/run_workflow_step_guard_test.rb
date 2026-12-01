# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    # The V2 workflow still sends a kind it does not know down the agent path until it runs Run a workflow steps itself:
    # the activities on that path must fail such a step instead of building an agent session for it.
    class RunWorkflowStepGuardTest < ActiveSupport::TestCase
      MESSAGE = "This step can't start a session."

      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        create(:agent_credential, user: @user, company: @company)
        body = create(:workflow, scope: @project, name: "Body")
        @workflow = create(:workflow, scope: @project, name: "Parent")
        with_feature(:workflow_action_steps, true, company: @company) do
          with_feature(:workflow_control_nodes, true, company: @company) do
            @node = @workflow.steps.create!(name: "Run body", kind: "run_workflow", kind_config: { "workflow_id" => body.id })
          end
        end
        @agent = create(:step, workflow: @workflow, name: "Agent", position: 9)
        @run = WorkflowService.enqueue(workflow: @workflow, project: @project, user: @user, source: :web)
        assert @run.persisted?, @run.errors.full_messages.to_sentence
        @node_run = create(:step_run, workflow_run: @run, step: @node)
        @agent_run = create(:step_run, workflow_run: @run, step: @agent)
        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
      end

      test "prepare fails a run_workflow step before it is marked running" do
        result = PrepareStepActivity.new.execute("step_run_id" => @node_run.id)

        assert result["failed"]
        assert_equal [ MESSAGE ], result["validation_errors"]
        assert_equal [ "failed", MESSAGE ], @node_run.reload.values_at(:state, :error_message)
        assert_nil @node_run.started_at
      end

      test "prepare still starts an agent step" do
        assert_nil PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)["failed"]
        assert_equal "running", @agent_run.reload.state
      end

      test "the launch refuses a run_workflow step for good and builds no session" do
        sessions = TerminalSession.count

        error = assert_raises(Temporalio::Error::ApplicationError) { run_activity(LaunchStepSessionActivity, { "step_run_id" => @node_run.id }) }

        assert error.non_retryable
        assert_equal "NotASessionStep", error.type
        assert_equal [ "failed", MESSAGE ], @node_run.reload.values_at(:state, :error_message)
        assert_equal sessions, TerminalSession.count
        assert_nil @node_run.terminal_session_id
      end

      test "the session service builds nothing for a step that is not an agent step" do
        sessions = TerminalSession.count

        assert_raises(SessionService::NotASessionStep) { SessionService.create_for_workflow_step(step_run: @node_run) }

        assert_equal sessions, TerminalSession.count
      end

      test "restoring a suspended session builds nothing for a step that is not an agent step" do
        origin = create(:terminal_session, :agent_session, project: @project, user: @user, state: "suspended")
        @node_run.update_columns(terminal_session_id: origin.id, state: "suspended")
        sessions = TerminalSession.count

        assert_raises(SessionService::NotASessionStep) { SessionService.restore_step(origin) }

        assert_equal sessions, TerminalSession.count
        assert_equal "suspended", @node_run.reload.state
      end
    end
  end
end
