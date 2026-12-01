# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    # A run that is cancelled or told to stop begins nothing: its row can be cancelled after the workflow scheduled the
    # activity (a child whose start was in flight when its parent stopped). The branch is live (`then`), so only the run guard
    # stands between each activity and its work.
    class RunGuardActivitiesTest < ActiveSupport::TestCase
      include BranchGuardFixture

      setup do
        build_branch_guard_run(verdict: "then")
        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      def stop!(how)
        how == :cancelled ? @run.update_columns(state: "cancelled") : @run.update_columns(stop_requested_at: Time.current)
      end

      def assert_refused(&)
        error = assert_raises(Temporalio::Error::ApplicationError, &)
        assert error.non_retryable
        assert_equal "RunStopped", error.type
        assert_equal Workflows::RunGuard::MESSAGE, error.message
      end

      %i[cancelled stop_requested].each do |how|
        test "a #{how} run prepares no step and its step stays unstarted" do
          stop!(how)

          assert_refused { PrepareStepActivity.new.execute("step_run_id" => @agent_run.id) }
          assert_nil @agent_run.reload.started_at
          assert_equal "pending", @agent_run.state
        end

        test "a #{how} run launches no session" do
          stop!(how)

          error = assert_raises(Temporalio::Error::ApplicationError) { LaunchStepSessionActivity.new.execute("step_run_id" => @agent_run.id) }
          assert error.non_retryable
          assert_match(/Workflow cancelled/, error.message, "the session admission refuses a stopped run itself")
          assert_nil @agent_run.reload.terminal_session
        end

        test "a #{how} run opens no approval and tells nobody" do
          stop!(how)
          Approvals::Notifier.expects(:opened).never

          assert_refused { OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => @approval.kind_config) }
          assert_equal "pending", @approval_run.reload.state
        end

        test "a #{how} run starts no wait" do
          stop!(how)

          assert_refused { StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config) }
          assert_equal "pending", @wait_run.reload.state
        end

        test "a #{how} run's action never reaches the send call" do
          server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [ { "name" => "create_invoice" } ])
          config = { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "create_invoice", "arguments" => {}, "effect" => "write" }
          step = with_feature(:workflow_action_steps, true, company: @company) do
            create(:step, workflow: @workflow, kind: "action", position: 20, kind_config: config)
          end
          step_run = create(:step_run, workflow_run: @run, step: step)
          stop!(how)
          ::MCP::ToolCaller.expects(:call).never

          result = StartActionActivity.new.execute("step_run_id" => step_run.id)

          assert_equal({ "mode" => "done", "outcome" => "cancelled" }, result)
          assert_equal "cancelled", step_run.reload.state
          assert_equal 0, ActionCall.where(step_run: step_run).count
          assert_nil step_run.action_attempted_at
        end
      end

      test "the stop handling still runs on a cancelled run" do
        stop!(:cancelled)

        assert_equal "cancelled", UpdateWorkflowRunStatusActivity.new.execute("workflow_run_id" => @run.id, "status" => "cancelled")["state"]
        status = StepSessionStatusActivity.new.execute("workflow_run_id" => @run.id, "step_run_ids" => [ @agent_run.id ])
        assert status["cancelled"]
      end

      test "a run that is not stopped starts its work as before" do
        assert_nil PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)["failed"]
        assert_equal({ "seconds" => 60 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config))
      end
    end
  end
end
