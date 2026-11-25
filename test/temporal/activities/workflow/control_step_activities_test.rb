# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class ControlStepActivitiesTest < ActiveSupport::TestCase
      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        @workflow = create(:workflow, scope: @project)
        @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
        approval = create(:step, workflow: @workflow, position: 1, kind: "approval", agent: nil,
                                 kind_config: { "timeout_seconds" => 3600 })
        wait = create(:step, workflow: @workflow, position: 2, kind: "wait", agent: nil,
                             kind_config: { "until_context_key" => "campaign.publish_at" })
        @approval_run = create(:step_run, workflow_run: @run, step: approval)
        @wait_run = create(:step_run, workflow_run: @run, step: wait)

        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      test "opening an approval parks the step run and returns its timeout" do
        result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal({ "timeout_seconds" => 3600, "on_timeout" => "fail" }, result)
        assert_equal "waiting_input", @approval_run.reload.state
        assert @approval_run.started_at
      end

      test "opening an approval again keeps the first started_at" do
        OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)
        first = @approval_run.reload.started_at

        travel 5.minutes do
          OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)
        end

        assert_equal first, @approval_run.reload.started_at
      end

      test "an expired approval with on_timeout fail fails with approval_timeout" do
        @approval_run.mark_awaiting_approval!

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "failed", result["outcome"]
        assert_equal "approval_timeout", @approval_run.reload.error_category
        assert_equal "No one approved within 1 h", @approval_run.error_message
      end

      test "an expired approval with on_timeout skip skips the step run" do
        @approval_run.step.update!(kind_config: { "timeout_seconds" => 1800, "on_timeout" => "skip" })
        @approval_run.mark_awaiting_approval!

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "skipped", result["outcome"]
        assert_equal "No one approved within 30 min", @approval_run.reload.skip_reason
      end

      test "expiring an approval someone already approved reports completed and changes nothing" do
        @approval_run.mark_completed!

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "completed", result["outcome"]
        assert_equal "completed", @approval_run.reload.state
      end

      test "a wait until a time in shared context returns the seconds left" do
        travel_to Time.zone.parse("2026-11-18T09:00:00Z") do
          @run.update!(shared_context: { "campaign" => { "publish_at" => "2026-11-18T10:00:00Z" } })

          result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id)

          assert_equal({ "seconds" => 3600 }, result)
          assert_equal "running", @wait_run.reload.state
          assert_equal Time.zone.parse("2026-11-18T10:00:00Z"), @wait_run.wait_until
        end
      end

      test "a wait until a time already past returns zero" do
        @run.update!(shared_context: { "campaign" => { "publish_at" => "2020-01-01T00:00:00Z" } })

        assert_equal({ "seconds" => 0 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id))
      end

      test "a wait whose context key is missing fails the step naming the key" do
        result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id)

        assert_match "campaign.publish_at", result["error"]
        assert_equal "failed", @wait_run.reload.state
        assert_equal "wait_invalid_time", @wait_run.error_category
      end

      test "a wait whose context value is not a time fails the step" do
        @run.update!(shared_context: { "campaign" => { "publish_at" => "tomorrow" } })

        result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id)

        assert_match "campaign.publish_at", result["error"]
        assert_equal "wait_invalid_time", @wait_run.reload.error_category
      end

      test "a fixed delay wait returns its delay and records when it ends" do
        @wait_run.step.update!(kind_config: { "delay_seconds" => 90 })

        freeze_time do
          assert_equal({ "seconds" => 90 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id))
          assert_equal 90.seconds.from_now, @wait_run.reload.wait_until
        end
      end

      test "finishing a wait completes the step run" do
        @wait_run.mark_running!

        assert_equal({ "ok" => true, "state" => "completed" },
                     FinishWaitActivity.new.execute("step_run_id" => @wait_run.id))
        assert_equal "completed", @wait_run.reload.state
      end

      test "finishing a wait leaves a step run that already ended alone and reports its state" do
        @wait_run.mark_cancelled!

        assert_equal({ "ok" => true, "state" => "cancelled" },
                     FinishWaitActivity.new.execute("step_run_id" => @wait_run.id))
        assert_equal "cancelled", @wait_run.reload.state
      end

      test "finishing a wait someone skipped reports skipped" do
        @wait_run.mark_running!
        @wait_run.mark_skipped!("Ship now")

        assert_equal({ "ok" => true, "state" => "skipped" },
                     FinishWaitActivity.new.execute("step_run_id" => @wait_run.id))
        assert_equal "skipped", @wait_run.reload.state
      end

      test "expiring an approval twice reports the same outcome and changes nothing" do
        @approval_run.mark_awaiting_approval!
        ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)
        before = @approval_run.reload.slice(:error_message, :completed_at)

        travel 1.minute do
          result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

          assert_equal "failed", result["outcome"]
        end

        assert_equal before, @approval_run.reload.slice(:error_message, :completed_at)
      end

      test "expiring a cancelled approval reports cancelled and changes nothing" do
        @approval_run.mark_cancelled!

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "cancelled", result["outcome"]
        assert_equal "cancelled", @approval_run.reload.state
      end

      # A revise that lands as the timer fires must not be overwritten by the expiry or read as an approval.
      test "expiring an approval a reviewer asked to revise reports revised and changes nothing" do
        @approval_run.mark_awaiting_approval!
        @approval_run.update!(decision: "revised", revision_instruction: "Shorter")

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "revised", result["outcome"]
        assert_equal "waiting_input", @approval_run.reload.state
        assert_nil @approval_run.error_message
      end

      test "the step status the run polls names a revise decision" do
        @approval_run.mark_awaiting_approval!
        @approval_run.update!(decision: "revised")

        result = run_activity(StepSessionStatusActivity, { "workflow_run_id" => @run.id, "step_run_ids" => [ @approval_run.id ] })

        assert_equal({ "state" => nil, "step_state" => "waiting_input", "decision" => "revised" },
                     result["sessions"][@approval_run.id.to_s])
      end

      test "starting a revision completes the revised approval and creates the agent step's attempt with the instruction" do
        producer = create(:step, workflow: @workflow, position: 3)
        @approval_run.step.update!(depends_on_step_ids: [ producer.id ], kind_config: { "timeout_seconds" => 3600, "max_revisions" => 1 })
        original = create(:step_run, :completed, workflow_run: @run, step: producer)
        @approval_run.mark_awaiting_approval!
        @approval_run.update!(decision: "revised", revision_instruction: "Mention overtime")
        input = { "approval_step_run_id" => @approval_run.id, "producer_step_id" => producer.id }

        first = nil
        assert_difference -> { @run.step_runs.where(step: producer).count }, 1 do
          first = StartRevisionActivity.new.execute(input)
          assert_equal first, StartRevisionActivity.new.execute(input), "a retried activity returns the same attempt"
        end

        revision = StepRun.find(first["step_run_id"])
        assert_equal [ "pending", "Mention overtime", @approval_run.id, 1 ],
                     [ revision.state, revision.revision_instruction, revision.revision_of_step_run_id, revision.retry_count ]
        assert_not_equal original.id, revision.id
        assert_equal [ "completed", "revised" ], [ @approval_run.reload.state, @approval_run.decision ]
      end

      test "starting a wait twice keeps the first started_at" do
        @wait_run.step.update!(kind_config: { "delay_seconds" => 90 })
        StartWaitActivity.new.execute("step_run_id" => @wait_run.id)
        first = @wait_run.reload.started_at

        travel 1.minute do
          assert_equal({ "seconds" => 90 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id))
        end

        assert_equal first, @wait_run.reload.started_at
      end

      test "starting a wait on a cancelled step run leaves it cancelled" do
        @wait_run.mark_cancelled!

        assert_equal({ "seconds" => 0 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id))
        assert_equal "cancelled", @wait_run.reload.state
      end

      test "a wait until a time more than six days away fails the step naming the key" do
        travel_to Time.zone.parse("2026-11-18T09:00:00Z") do
          @run.update!(shared_context: { "campaign" => { "publish_at" => "2026-11-24T09:00:01Z" } })

          result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id)

          assert_equal "Wait time at shared context key `campaign.publish_at` is more than 6 days away", result["error"]
          assert_equal "failed", @wait_run.reload.state
          assert_equal "wait_invalid_time", @wait_run.error_category
        end
      end

      test "a wait until exactly six days away waits" do
        travel_to Time.zone.parse("2026-11-18T09:00:00Z") do
          @run.update!(shared_context: { "campaign" => { "publish_at" => "2026-11-24T09:00:00Z" } })

          assert_equal({ "seconds" => 518_400 }, StartWaitActivity.new.execute("step_run_id" => @wait_run.id))
        end
      end

      test "opening an approval uses the config the run started with, not the step's current one" do
        @approval_run.step.update_columns(kind: "agent", kind_config: {})

        result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id,
                                                  "kind_config" => { "timeout_seconds" => 600, "on_timeout" => "skip" })

        assert_equal({ "timeout_seconds" => 600, "on_timeout" => "skip" }, result)
      end

      test "opening an approval with no valid timeout fails the step" do
        @approval_run.step.update_columns(kind: "agent", kind_config: {})

        result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert result["error"]
        assert_equal "failed", @approval_run.reload.state
      end

      test "opening an approval leaves a cancelled step run cancelled" do
        @approval_run.mark_cancelled!

        result = OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal 3600, result["timeout_seconds"]
        assert_equal "cancelled", @approval_run.reload.state
      end

      test "opening an approval again after it was approved leaves it completed" do
        OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)
        @approval_run.reload.mark_completed!

        OpenApprovalActivity.new.execute("step_run_id" => @approval_run.id)

        assert_equal "completed", @approval_run.reload.state
      end

      test "an expired approval whose recorded config has no timeout names the step's own timeout" do
        @approval_run.mark_awaiting_approval!

        ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => { "on_timeout" => "fail" })

        assert_equal "No one approved within 1 h", @approval_run.reload.error_message
      end

      test "an expired approval with no timeout anywhere never says it waited 0" do
        @approval_run.mark_awaiting_approval!
        @approval_run.step.update_columns(kind_config: {})

        ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id, "kind_config" => { "on_timeout" => "fail" })

        assert_equal "No one approved in time", @approval_run.reload.error_message
      end

      test "expiring an approval uses the config the run started with" do
        @approval_run.mark_awaiting_approval!
        @approval_run.step.update_columns(kind: "agent", kind_config: {})

        result = ExpireApprovalActivity.new.execute("step_run_id" => @approval_run.id,
                                                    "kind_config" => { "timeout_seconds" => 1800, "on_timeout" => "skip" })

        assert_equal "skipped", result["outcome"]
        assert_equal "No one approved within 30 min", @approval_run.reload.skip_reason
      end

      test "starting a wait uses the config the run started with, not the step's current one" do
        @wait_run.step.update_columns(kind: "agent", kind_config: {})

        result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id, "kind_config" => { "delay_seconds" => 90 })

        assert_equal({ "seconds" => 90 }, result)
        assert_equal "running", @wait_run.reload.state
      end

      test "starting a wait with neither a delay nor a context key fails the step" do
        @wait_run.step.update_columns(kind: "agent", kind_config: {})

        result = StartWaitActivity.new.execute("step_run_id" => @wait_run.id)

        assert result["error"]
        assert_equal "failed", @wait_run.reload.state
        assert_equal "wait_invalid_time", @wait_run.error_category
      end
    end
  end
end
