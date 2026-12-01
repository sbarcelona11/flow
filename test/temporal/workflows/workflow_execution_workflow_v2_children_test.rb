# frozen_string_literal: true

require "test_helper"

# A Run a workflow step in the V2 execution workflow runs its body as a child
# workflow. The scenarios of TemporalHistoryScenarios.child_run_scenarios script
# the activities; the calls they received say what the parent did.
module Workflows
  class WorkflowExecutionWorkflowV2ChildrenTest < ActiveSupport::TestCase
    PARENT = TemporalHistoryScenarios::RUN_ID
    CHILD = TemporalHistoryScenarios::CHILD_RUN_ID

    Execution = Data.define(:outcome, :history, :calls) do
      def inputs(activity) = calls.filter_map { |name, input| input if name == "workflow_#{activity}_activity" }
      def names = calls.map(&:first).map { |name| name.delete_prefix("workflow_").delete_suffix("_activity") }
      def statuses(run_id) = inputs(:update_workflow_run_status).select { |i| i["workflow_run_id"] == run_id }.pluck("status")
    end

    def scenario(name) = TemporalHistories.scenarios.find { |s| s.name == name && s.workflow == WorkflowExecutionWorkflowV2 }

    def execute(scenario)
      calls = Queue.new
      spied = scenario.activities.to_h do |name, handler|
        [ name, lambda { |input, call|
          calls << [ name, input ]
          handler.call(input, call)
        } ]
      end
      outcome, history = TemporalHistories.run(scenario.with(activities: spied))
      Execution.new(outcome, history, calls.size.times.map { calls.pop })
    end

    test "a single child completed completes the node" do
      run = execute(scenario("run_workflow_child_completed"))

      assert_equal :completed, run.outcome
      assert_equal %w[start_children child_closed finish_children], run.names.grep(/children|child_closed/)
      assert_equal [ { "step_run_id" => 11, "stopped" => nil } ], run.inputs(:finish_children)
      assert_equal %w[completed], run.statuses(CHILD).last(1)
      assert_equal %w[running completed], run.statuses(PARENT)
      assert_operator run.names.index("child_closed"), :>, run.calls.rindex { |name, input| name.include?("update_workflow_run_status") && input["workflow_run_id"] == CHILD },
        "the node is closed only after the child's run ended"
      start = history_events(run, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED).sole.start_child_workflow_execution_initiated_event_attributes
      assert_equal :PARENT_CLOSE_POLICY_REQUEST_CANCEL, start.parent_close_policy
      assert_in_delta WorkflowExecutionWorkflowV2::RUN_TIMEOUT, start.workflow_execution_timeout.seconds, 3600
    end

    test "a child gets what is left of the run time, never less than a minute" do
      full = WorkflowExecutionWorkflowV2::RUN_TIMEOUT
      day = 86_400

      assert_equal full, WorkflowExecutionWorkflowV2.child_execution_timeout(0)
      assert_equal full - (38 * day), WorkflowExecutionWorkflowV2.child_execution_timeout(38 * day)
      assert_equal 60, WorkflowExecutionWorkflowV2.child_execution_timeout(41 * day)
    end

    test "a failed child goes to the node's on_failure" do
      scenario = scenario("run_workflow_child_failed")
      steps = ->(input) { [ { "step_id" => 1, "step_run_id" => 11, "kind" => "run_workflow", "kind_config" => {}, "on_failure" => "skip", "position" => 1,
                              "auto_run" => true, "depends_on_step_ids" => [], "max_retries" => 0, "skip_policy" => "never" },
                            { "step_id" => 2, "step_run_id" => 12, "kind" => "action", "kind_config" => TemporalHistoryScenarios::CHILD_READ,
                              "position" => 2, "auto_run" => true, "depends_on_step_ids" => [ 1 ], "on_failure" => "fail", "max_retries" => 0,
                              "skip_policy" => "never" } ] if input["workflow_run_id"] == PARENT }
      original = scenario.activities["workflow_prepare_step_list_activity"]
      scenario = scenario.with(activities: scenario.activities.merge(
        "workflow_prepare_step_list_activity" => ->(input, call) { steps.call(input) || original.call(input, call) },
        "workflow_start_action_activity" => lambda { |input, _call|
          { "mode" => "done", "outcome" => input["step_run_id"] == 21 ? "failed" : "completed" }
        }
      ))
      run = execute(scenario)

      assert_equal :completed, run.outcome
      assert_equal [ 11 ], run.inputs(:mark_step_skipped).pluck("step_run_id")
      assert_includes run.inputs(:start_action).pluck("step_run_id"), 12
      assert_equal %w[running completed], run.statuses(PARENT)
      assert_equal %w[failed], run.statuses(CHILD).last(1)
    end

    test "a child approval is decided through the child's own signal" do
      run = execute(scenario("run_workflow_child_approval"))

      assert_equal :completed, run.outcome
      assert_equal [ 21 ], run.inputs(:open_approval).pluck("step_run_id")
      assert_equal %w[completed], run.statuses(CHILD).last(1)
      assert_equal %w[running completed], run.statuses(PARENT)
      assert_empty run.inputs(:finish_children).reject { |input| input["stopped"].nil? }
    end

    test "the parent cancelled while the child runs cancels the child and ends cancelled" do
      run = execute(scenario("run_workflow_parent_cancelled"))

      assert_equal :completed, run.outcome
      assert_equal [ { "step_run_id" => 11, "reason" => "cancelled" } ], run.inputs(:cancel_children)
      assert_equal [ { "step_run_id" => 11, "stopped" => "cancelled" } ], run.inputs(:finish_children)
      assert_operator run.names.index("cancel_children"), :<, run.names.index("finish_children")
      assert_equal %w[cancelled], run.statuses(CHILD).last(1)
      assert_equal %w[running cancelled], run.statuses(PARENT)
    end

    test "a refused item ends the node without starting a child" do
      run = execute(scenario("run_workflow_refused_before_start"))

      assert_equal :completed, run.outcome
      assert_equal %w[start_children], run.names.grep(/children|child_closed/)
      assert_empty run.statuses(CHILD)
      assert_equal %w[running failed], run.statuses(PARENT)
      assert_empty history_events(run, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED)
    end

    test "a child gets the parent's cancel request and the parent ends cancelled" do
      run = execute(scenario("run_workflow_child_cancel_request"))

      assert_equal :cancelled, run.outcome
      assert_equal 1, history_events(run, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED).size
      assert_empty run.inputs(:cancel_children)
      assert_empty run.inputs(:finish_children)
      assert_equal %w[running], run.statuses(CHILD), "a child cancelled by Temporal alone never writes its status"
      assert_equal %w[running], run.statuses(PARENT)
    end

    test "every recorded child start names the child, closes with the parent's cancel request and refuses a reused id" do
      starts = %w[child_completed child_failed parent_cancelled child_approval child_cancel_request].map do |name|
        path = Dir[TemporalHistories::DIR.join("workflow_execution_workflow_v2/run_workflow_#{name}/*.json")].max
        events = Temporalio::WorkflowHistory.from_history_json(File.read(path)).events
        events.find { |event| event.event_type == :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED }
          .start_child_workflow_execution_initiated_event_attributes
      end

      starts.each do |attrs|
        assert_equal "workflow-execution-201", attrs.workflow_id
        assert_equal :PARENT_CLOSE_POLICY_REQUEST_CANCEL, attrs.parent_close_policy
        assert_equal :WORKFLOW_ID_REUSE_POLICY_REJECT_DUPLICATE, attrs.workflow_id_reuse_policy
        assert_in_delta WorkflowExecutionWorkflowV2::RUN_TIMEOUT, attrs.workflow_execution_timeout.seconds, 3600,
          "a parent that just started gives its child nearly the whole run time"
      end
    end

    test "a cancel that arrives while the children start starts none and ends the node cancelled" do
      scenario = scenario("run_workflow_child_completed")
      start = scenario.activities["workflow_start_children_activity"]
      cancelling = lambda { |input, call|
        context = Temporalio::Activity::Context.current
        context.client.workflow_handle(context.info.workflow_id).signal("workflow_cancelled")
        start.call(input, call)
      }
      run = execute(scenario.with(activities: scenario.activities.merge("workflow_start_children_activity" => cancelling)))

      assert_equal :completed, run.outcome
      assert_empty history_events(run, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED)
      assert_empty run.inputs(:cancel_children)
      assert_equal [ { "step_run_id" => 11, "stopped" => "cancelled" } ], run.inputs(:finish_children)
      assert_equal %w[running cancelled], run.statuses(PARENT)
    end

    test "a child that already ran under its id is not started again and its closed run is read" do
      scenario = scenario("run_workflow_child_completed")
      start = scenario.activities["workflow_start_children_activity"]
      # The time-skipping server can fire this activity's start-to-close timeout while the earlier child runs in real
      # time, and the retry would run the body a second time: the earlier child runs on the first attempt only.
      ran_earlier = Queue.new
      earlier = lambda { |input, call|
        context = Temporalio::Activity::Context.current
        if ran_earlier.empty?
          ran_earlier << true
          context.client.execute_workflow("workflow_execution_workflow_v2", { workflow_run_id: CHILD },
            id: TemporalHistoryScenarios::CHILD_WORKFLOW_ID, task_queue: context.info.task_queue)
        end
        start.call(input, call)
      }
      run = execute(scenario.with(activities: scenario.activities.merge("workflow_start_children_activity" => earlier)))

      assert_equal :completed, run.outcome
      assert_empty history_events(run, :EVENT_TYPE_CHILD_WORKFLOW_EXECUTION_STARTED)
      assert_equal 1, history_events(run, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_FAILED).size
      assert_equal 1, run.inputs(:start_action).count { |input| input["step_run_id"] == 21 }, "the body ran once"
      assert_equal %w[child_closed finish_children], run.names.grep(/child_closed|finish_children/)
      assert_equal %w[running completed], run.statuses(PARENT)
    end

    test "existing kinds take no new command" do
      run = execute(scenario("mcp_action_completed"))
      recorded = Dir[TemporalHistories::DIR.join("workflow_execution_workflow_v2/mcp_action_completed/*.json")].first
      recorded_events = Temporalio::WorkflowHistory.from_history_json(File.read(recorded)).events

      assert_equal commands(recorded_events), commands(run.history.events)
    end

    private

    def history_events(run, type) = run.history.events.select { |event| event.event_type == type }

    def commands(events)
      events.filter_map do |event|
        case event.event_type
        when :EVENT_TYPE_ACTIVITY_TASK_SCHEDULED
          [ :activity, event.activity_task_scheduled_event_attributes.activity_type.name ]
        when :EVENT_TYPE_TIMER_STARTED, :EVENT_TYPE_START_CHILD_WORKFLOW_EXECUTION_INITIATED,
             :EVENT_TYPE_MARKER_RECORDED
          [ event.event_type ]
        end
      end
    end
  end
end
