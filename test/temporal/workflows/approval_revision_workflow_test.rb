# frozen_string_literal: true

require "test_helper"

# A reviewer's "request another version": the whole V2 execution runs against scripted activities
# (TemporalHistoryScenarios.revised_approval), and the activities it called say what it did.
module Workflows
  class ApprovalRevisionWorkflowTest < ActiveSupport::TestCase
    WAITING = TemporalHistoryScenarios.control_session("waiting_input")
    APPROVED = TemporalHistoryScenarios.control_session("completed")
    REJECTED = TemporalHistoryScenarios.control_session("failed")
    REVISED = TemporalHistoryScenarios.revised_session
    FINISHED = TemporalHistoryScenarios.finished_session

    def execute(**options)
      scenario = TemporalHistoryScenarios.revised_approval("revision-test", **options)
      calls = Queue.new
      spied = scenario.activities.to_h do |name, handler|
        [ name, lambda { |input, call|
          calls << [ name, input ]
          handler.call(input, call)
        } ]
      end
      outcome, = TemporalHistories.run(scenario.with(activities: spied))
      assert_equal :completed, outcome
      Execution.new(calls.size.times.map { calls.pop })
    end

    Execution = Data.define(:calls) do
      def inputs(activity) = calls.filter_map { |name, input| input if name == "workflow_#{activity}_activity" }
      def step_runs(activity) = inputs(activity).map { |input| input["step_run_id"] }
      def run_status = inputs(:update_workflow_run_status).last["status"]
    end

    test "a revise re-runs the reviewed step on a new attempt, then opens a new review that can approve" do
      run = execute(answers: { 11 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ], 900 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ { "approval_step_run_id" => 12, "producer_step_id" => 1 } ], run.inputs(:start_revision)
      assert_equal [ 11, 800 ], run.step_runs(:prepare_step)
      assert_equal [ 11, 800 ], run.step_runs(:complete_step)
      assert_equal [ 12, 900 ], run.step_runs(:open_approval)
      assert_equal [ { "workflow_run_id" => TemporalHistoryScenarios::RUN_ID, "step_id" => 2, "force_new" => true } ],
                   run.inputs(:create_step_run)
    end

    test "a revise signalled to the run is acted on without waiting for a poll to see it" do
      run = execute(drive: lambda { |driver|
                      driver.await_timer(1)
                      driver.signal(:step_revised, 12)
                    },
                    answers: { 11 => [ FINISHED ], 12 => [ WAITING ], 800 => [ FINISHED ], 900 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ 12 ], run.inputs(:start_revision).map { |input| input["approval_step_run_id"] }
      assert_equal [ 12, 900 ], run.step_runs(:open_approval)
    end

    test "the reopened review gets a fresh timeout and expires like any approval" do
      run = execute(timeout: 60, answers: { 11 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ], 900 => [ WAITING ] })

      assert_equal "failed", run.run_status
      assert_equal [ 900 ], run.step_runs(:expire_approval)
    end

    test "a reject after a revision fails the run as a reject does" do
      run = execute(answers: { 11 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ], 900 => [ WAITING, REJECTED ] })

      assert_equal "failed", run.run_status
      assert_equal [ 12, 900 ], run.step_runs(:open_approval)
    end

    test "a revise that lands as the review times out is taken as a revise, not an expiry" do
      run = execute(timeout: 60, expire: { 12 => "revised" },
                    answers: { 11 => [ FINISHED ], 12 => [ WAITING ], 800 => [ FINISHED ], 900 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ 12 ], run.step_runs(:expire_approval)
      assert_equal [ 12 ], run.inputs(:start_revision).map { |input| input["approval_step_run_id"] }
    end

    test "an interactive step's new version waits for its person like the first one did" do
      ready = { "state" => "ready", "step_state" => "running" }
      done = { "state" => "ready", "step_state" => "completed" }
      run = execute(mode: "interactive",
                    answers: { 11 => [ done ], 12 => [ WAITING, REVISED ], 800 => [ ready, done ], 900 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ 11, 800 ], run.step_runs(:complete_step)
    end

    test "a new version that fails and is skipped by on_failure reopens the review on the earlier outputs" do
      run = execute(producer: { "on_failure" => "skip" }, failing: [ 800 ],
                    answers: { 11 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ], 900 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ 800 ], run.step_runs(:mark_step_skipped)
      assert_equal [ 12, 900 ], run.step_runs(:open_approval)
    end

    test "a new version that fails with on_failure fail fails the run without reopening the review" do
      run = execute(failing: [ 800 ], answers: { 11 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ] })

      assert_equal "failed", run.run_status
      assert_equal [ 12 ], run.step_runs(:open_approval)
    end

    test "each revision gets the step's whole retry budget" do
      run = execute(producer: { "on_failure" => "retry", "max_retries" => 1 }, failing: [ 11, 800 ],
                    answers: { 11 => [ FINISHED ], 900 => [ FINISHED ], 12 => [ WAITING, REVISED ], 800 => [ FINISHED ],
                               901 => [ FINISHED ], 902 => [ WAITING, APPROVED ] })

      assert_equal "completed", run.run_status
      assert_equal [ 11, 900, 800, 901 ], run.step_runs(:prepare_step)
      assert_equal [ 12, 902 ], run.step_runs(:open_approval)
    end
  end
end
