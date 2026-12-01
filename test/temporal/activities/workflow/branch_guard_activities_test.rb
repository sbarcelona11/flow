# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    # Each test starts the activity directly on a run whose condition took `else`, for a step on `then`, as if
    # CheckSkipActivity had failed and the skip policy had let the step through.
    class BranchGuardActivitiesTest < ActiveSupport::TestCase
      include BranchGuardFixture

      REASON = "Branch not taken (Is LinkedIn on)"

      setup do
        build_branch_guard_run
        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      test "an agent on a dead branch never prepares or launches" do
        result = PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)

        assert result["failed"]
        assert_equal [ REASON ], result["validation_errors"]
        assert_equal [ "failed", "branch_not_taken", REASON ], @agent_run.reload.values_at(:state, :error_category, :error_message)
        assert_nil @agent_run.terminal_session_id
        assert_nil @agent_run.started_at
      end

      test "the launch refuses a dead-branch agent for good and creates no session" do
        error = assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @agent_run.id })
        end

        assert error.non_retryable
        assert_equal "BranchNotTaken", error.type
        assert_equal [ "failed", "branch_not_taken" ], @agent_run.reload.values_at(:state, :error_category)
        assert_nil @agent_run.terminal_session
      end

      test "an approval on a dead branch never opens and tells nobody" do
        Approvals::Notifier.expects(:opened).never
        result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => @approval.kind_config)

        assert_equal REASON, result["error"]
        assert_equal [ "failed", "branch_not_taken" ], @approval_run.reload.values_at(:state, :error_category)
        assert_nil @approval_run.started_at
      end

      test "a wait on a dead branch never starts" do
        result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config)

        assert_equal REASON, result["error"]
        assert_equal [ "failed", "branch_not_taken" ], @wait_run.reload.values_at(:state, :error_category)
        assert_nil @wait_run.wait_until
        assert_nil @wait_run.started_at
      end

      test "a guard that cannot read the database raises and nothing starts" do
        Workflows::Branches.stubs(:for_run).raises(ActiveRecord::ConnectionNotEstablished)

        assert_raises(ActiveRecord::ConnectionNotEstablished) { PrepareStepActivity.new.execute("step_run_id" => @agent_run.id) }
        assert_raises(ActiveRecord::ConnectionNotEstablished) { OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id) }
        assert_raises(ActiveRecord::ConnectionNotEstablished) { StartWaitActivity.new.execute("step_run_id" => @wait_run.id) }
        assert_raises(ActiveRecord::ConnectionNotEstablished) { run_activity(LaunchStepSessionActivity, { "step_run_id" => @agent_run.id }) }
        assert_equal %w[pending] * 3, [ @agent_run, @approval_run, @wait_run ].map { |run| run.reload.state }
      end

      test "a live step passes every guard" do
        @run.step_runs.where(step: @condition).update_all(branch_verdict: "then")

        assert_nil PrepareStepActivity.new.execute("step_run_id" => @agent_run.id)["failed"]
        assert_equal "running", @agent_run.reload.state
        assert_equal({ "timeout_seconds" => 3600, "on_timeout" => "fail" },
                     OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => @approval.kind_config))
        assert_equal "waiting_input", @approval_run.reload.state
        assert_equal({ "seconds" => 60 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => @wait.kind_config))
        assert_equal "running", @wait_run.reload.state
        run_activity(LaunchStepSessionActivity, { "step_run_id" => @agent_run.id })
        assert_not_equal "branch_not_taken", @agent_run.reload.error_category
      end
    end
  end
end
