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

      def assert_cancelled(step_run)
        step_run.reload
        assert_equal "cancelled", step_run.state
        assert_equal Workflows::RunGuard::MESSAGE, step_run.error_message
      end

      %i[cancelled stop_requested].each do |how|
        test "a #{how} run prepares no step and its step stays unstarted" do
          stop!(how)

          result = PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)

          assert result["failed"]
          assert_equal [ Workflows::RunGuard::MESSAGE ], result["validation_errors"]
          assert_nil @agent_run.reload.started_at
          assert_cancelled @agent_run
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

          result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => @approval.kind_config)

          assert_equal({ "error" => Workflows::RunGuard::MESSAGE }, result)
          assert_cancelled @approval_run
        end

        test "a #{how} run starts no wait" do
          stop!(how)

          result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config)

          assert_equal({ "error" => Workflows::RunGuard::MESSAGE }, result)
          assert_cancelled @wait_run
        end

        test "a #{how} run's action never reaches the send call" do
          step_run, = action_step_run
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

      def action_step_run
        server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [ { "name" => "create_invoice" } ])
        config = { "target" => "mcp_tool", "mcp_server_id" => server.id, "tool" => "create_invoice", "arguments" => {}, "effect" => "write" }
        step = with_feature(:workflow_action_steps, true, company: @company) do
          create(:step, workflow: @workflow, kind: "action", position: 20, kind_config: config)
        end
        WorkflowRun.where(id: @run.id).update_all(step_graph: Workflows::RunGraph.snapshot(@workflow.reload))
        [ create(:step_run, workflow_run: @run, step: step), config ]
      end

      test "an attempted action on a stopped run still ends as outcome unknown" do
        step_run, = action_step_run
        step_run.update_columns(action_attempted_at: Time.current, state: "running")
        call = ActionCall.create!(step_run: step_run, target_type: "mcp_tool", effect: "write", attempted_at: Time.current)
        stop!(:cancelled)
        ::MCP::ToolCaller.expects(:call).never

        result = StartActionActivity.new.execute("step_run_id" => step_run.id)

        assert_equal({ "mode" => "done", "outcome" => "failed" }, result)
        assert_equal [ "failed", "action_outcome_unknown" ], step_run.reload.values_at(:state, :error_category)
        assert_equal "unknown", call.reload.outcome
      end

      test "an open queued job on a stopped run keeps its handle and the next poll fails it unsent" do
        step_run, config = action_step_run
        job = create(:action_job, step_run: step_run, state: "queued", target_type: "mcp_tool", kind_config: config)
        stop!(:cancelled)
        ::MCP::ToolCaller.expects(:call).never

        result = StartActionActivity.new.execute("step_run_id" => step_run.id)

        assert_equal "async", result["mode"]
        assert_equal "queued", job.reload.state

        assert_equal "failed", Actions::Pipeline.submit_queued(job)
        assert_equal Actions::Pipeline::CANCELLED_UNSENT, job.reload.error
        assert_equal "cancelled", step_run.reload.state
      end

      test "a run that is not stopped starts its work as before" do
        assert_nil PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)["failed"]
        assert_equal({ "seconds" => 60 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config))
        assert_equal({ "timeout_seconds" => 3600, "on_timeout" => "fail" },
                     OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => @approval.kind_config))
      end
    end
  end
end
