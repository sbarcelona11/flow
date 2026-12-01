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

      # The child runs open after each status change of a child, in the order the activities ran.
      def open_children
        open = []
        inputs(:update_workflow_run_status).filter_map do |input|
          id = input["workflow_run_id"]
          next if id == PARENT

          input["status"] == "running" ? open |= [ id ] : open -= [ id ]
          open.dup
        end
      end

      def started_ids = history.events.filter_map { |event| event.start_child_workflow_execution_initiated_event_attributes&.workflow_id }
      def closed_ids = inputs(:child_closed).pluck("child_run_id")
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

    test "three items run at most two at a time" do
      run = execute(scenario("for_each_three_items_two_parallel"))

      assert_equal :completed, run.outcome
      assert_equal 2, run.open_children.map(&:size).max, "never three open at once"
      order = run.inputs(:update_workflow_run_status).filter_map { |input| [ input["workflow_run_id"], input["status"] ] unless input["workflow_run_id"] == PARENT }
      assert_operator order.index([ CHILD + 2, "running" ]), :>, order.index { |id, status| status == "completed" && id < CHILD + 2 },
        "the third starts after the first closed"
      assert_equal (0..2).map { |i| "workflow-execution-#{CHILD + i}" }.sort, run.started_ids.sort
      assert_equal (0..2).map { |i| CHILD + i }.sort, run.closed_ids.sort
      assert_equal [ { "step_run_id" => 11, "stopped" => nil } ], run.inputs(:finish_children)
      assert_equal %w[running completed], run.statuses(PARENT)
    end

    test "one failed item with continue still runs the rest" do
      run = execute(scenario("for_each_one_failed_continue"))

      assert_equal :completed, run.outcome
      assert_equal 3, run.started_ids.size
      assert_equal 3, run.closed_ids.size
      assert_empty run.inputs(:cancel_children)
      assert_equal %w[running failed], run.statuses(CHILD + 1)
      assert_equal %w[running completed], run.statuses(CHILD + 2)
      assert_equal %w[running failed], run.statuses(PARENT)
      assert_operator run.names.rindex("child_closed"), :<, run.names.index("finish_children")
    end

    test "fail_fast cancels the running child and starts no more" do
      run = execute(scenario("for_each_fail_fast_cancels_running"))

      assert_equal :completed, run.outcome
      assert_equal [ { "step_run_id" => 11, "reason" => "stopped" } ], run.inputs(:cancel_children)
      assert_equal [ CHILD ], run.closed_ids, "no closed after the stop"
      assert_equal %w[workflow-execution-201 workflow-execution-202], run.started_ids.sort, "the queued item is never started"
      assert_empty cancel_requests(run), "a started child gets the row and the signal and runs its own stop path"
      assert_equal [ { "step_run_id" => 11, "stopped" => nil } ], run.inputs(:finish_children)
      assert_operator run.names.index("cancel_children"), :<, run.names.index("finish_children")
    end

    test "a stop with nothing running starts no queued item and has nothing to cancel" do
      run = execute(scenario("for_each_budget_stop"))

      assert_equal :completed, run.outcome
      assert_equal %w[workflow-execution-201], run.started_ids
      assert_equal [ CHILD ], run.closed_ids
      assert_empty run.inputs(:cancel_children)
      assert_empty cancel_requests(run)
      assert_equal [ { "step_run_id" => 11, "stopped" => nil } ], run.inputs(:finish_children)
      assert_equal %w[running failed], run.statuses(PARENT)
    end

    test "no child starts while a finished child still awaits its closed call" do
      stop = { "stop" => true, "cancelled" => false }
      scenario = TemporalHistoryScenarios.for_each_scenario(WorkflowExecutionWorkflowV2, "for_each_start_after_closed",
        items: 3, max_parallel: 2, finish: %w[failed],
        closed: lambda { |_input, call|
          await_child_completions(2) if call.zero?
          call.zero? ? nil : stop
        })
      run = execute(scenario)

      assert_equal :completed, run.outcome
      assert_equal 2, run.started_ids.size, "the third item waits for the closed call of the second child, which stops the loop"
      assert_equal 2, run.closed_ids.size
    end

    test "after a stop no other closed child is asked about" do
      stop = { "stop" => true, "cancelled" => false }
      scenario = TemporalHistoryScenarios.for_each_scenario(WorkflowExecutionWorkflowV2, "for_each_stop_with_two_closed",
        items: 3, max_parallel: 3, finish: %w[failed],
        closed: lambda { |_input, call|
          await_child_completions(3) if call.zero?
          call.zero? ? nil : stop
        })
      run = execute(scenario)

      assert_equal :completed, run.outcome
      assert_equal 2, run.closed_ids.size, "the third closed child is left alone once the loop stopped"
      assert_empty run.inputs(:cancel_children)
      assert_equal [ { "step_run_id" => 11, "stopped" => nil } ], run.inputs(:finish_children)
    end

    test "the parent cancelled while children run cancels them and starts no more" do
      run = execute(scenario("for_each_parent_cancelled"))

      assert_equal :completed, run.outcome
      assert_equal [ { "step_run_id" => 11, "reason" => "cancelled" } ], run.inputs(:cancel_children)
      assert_equal [ { "step_run_id" => 11, "stopped" => "cancelled" } ], run.inputs(:finish_children)
      assert_empty run.closed_ids, "a cancelled loop asks nothing about its children"
      assert_equal %w[workflow-execution-201 workflow-execution-202], run.started_ids.sort
      assert_empty cancel_requests(run), "a started child is not cut off by a Temporal cancel"
      assert_equal %w[cancelled cancelled], [ CHILD, CHILD + 1 ].map { |id| run.statuses(id).last }, "each child ran its own stop path"
      assert_equal %w[running cancelled], run.statuses(PARENT)
      assert_operator run.names.index("finish_children"), :>, run.calls.rindex { |name, input| name.include?("update_workflow_run_status") && input["workflow_run_id"] == CHILD + 1 },
        "finish comes after the children closed"
    end

    test "a node retry starts only the failed item and never closes a reused one" do
      run = execute(scenario("for_each_retry_failed_items"))

      assert_equal :completed, run.outcome
      assert_equal 2, run.inputs(:start_children).size
      assert_equal %w[workflow-execution-201 workflow-execution-202 workflow-execution-203], run.started_ids.sort
      assert_equal [ CHILD, CHILD + 1, CHILD + 2 ], run.closed_ids.sort
      assert_equal [ { "step_run_id" => 11, "stopped" => nil }, { "step_run_id" => 900, "stopped" => nil } ], run.inputs(:finish_children)
      assert_equal %w[running completed], run.statuses(PARENT)
    end

    test "an empty list finishes at once" do
      run = execute(scenario("for_each_empty_list"))

      assert_equal :completed, run.outcome
      assert_equal %w[start_children finish_children], run.names.grep(/children|child_closed/)
      assert_empty run.started_ids
      assert_equal %w[running completed], run.statuses(PARENT)
    end

    test "a hundred items in a window of ten stay well inside the history budget" do
      scenario = TemporalHistoryScenarios.for_each_scenario(WorkflowExecutionWorkflowV2, "for_each_hundred_items",
        items: 100, max_parallel: 10, delay: 1)
      run = execute(scenario)

      assert_equal :completed, run.outcome
      assert_equal 100, run.started_ids.size
      assert_operator run.history.events.size, :<, 2_000
    end

    test "no item value is in the history" do
      marker = "ITEM-VALUE-7f3a"
      run, seen = run_for_each_with_item_marker(marker)

      assert_equal :completed, run.outcome
      assert_equal "completed", @run.reload.state
      assert_equal 2, @node_run.reload.child_runs.count { |child| child.state == "completed" }
      assert_not_includes run.history.to_history_json, marker
      assert_not_includes seen.join, marker, "no activity of the parent or of a child took or returned an item value"
      assert_includes seen.join, "workflow_start_children_activity"
      step_runs = @node_run.child_runs.flat_map(&:step_runs)
      assert_equal 4, step_runs.size
      assert(step_runs.all?(&:completed?), "the body step that reads the item ran")
      shaped = @node_run.child_runs.flat_map { |child| child.workflow_run_assets.where(name: "shaped.json").to_a }
      assert_equal 2, shaped.size
      assert(shaped.all? { |asset| asset.file.read.include?(marker) }, "the item reached the step, and only the database holds it")
    end

    test "existing kinds take no new command" do
      run = execute(scenario("mcp_action_completed"))
      recorded = Dir[TemporalHistories::DIR.join("workflow_execution_workflow_v2/mcp_action_completed/*.json")].first
      recorded_events = Temporalio::WorkflowHistory.from_history_json(File.read(recorded)).events

      assert_equal commands(recorded_events), commands(run.history.events)
    end

    private

    # The item values live only in the run's shared context; the activities are the real ones over a database-backed run, so
    # what is checked is what they actually take and return.
    def run_for_each_with_item_marker(marker)
      company = create(:company)
      user = create(:user, company: company)
      project = create(:project, company: company, owner: user)
      create(:agent_credential, user: user, company: company)
      inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
      body = create(:workflow, scope: project, name: "Per item", config: { "inputs" => inputs })
      parent = create(:workflow, scope: project, name: "Parent")
      config = { "workflow_id" => body.id, "output_name" => "reports", "collect" => [],
                 "for_each" => { "items" => { "context" => "input.list" }, "item_key" => "id", "max_parallel" => 2 } }
      seen = []
      with_feature(:workflow_action_steps, true, company: company) do
        with_feature(:workflow_control_nodes, true, company: company) do
        pause = create(:step, workflow: body, name: "Pause", position: 1, kind: "wait", agent: nil, kind_config: { "delay_seconds" => 1 })
        create(:step, workflow: body, name: "Shape", position: 2, kind: "action", agent: nil, depends_on_step_ids: [ pause.id ],
          kind_config: { "target" => "transform", "expression" => "item", "output_format" => "json", "output_name" => "shaped.json",
                         "arguments" => { "item" => "{{context:input.item}}" } })
          create(:step, workflow: parent, name: "Each", position: 1, kind: "run_workflow", agent: nil, kind_config: config)
          @run = WorkflowService.enqueue(workflow: parent, project: project, user: user, source: :web)
          assert @run.persisted?, @run.errors.full_messages.to_sentence
          list = [ { "id" => "a", "note" => marker }, { "id" => "b", "note" => marker } ]
          @run.update_columns(shared_context: @run.shared_context.merge("input" => { "list" => list }))
          @node_run = @run.step_runs.find_by!(step: parent.steps.sole)
          scenario = TemporalHistories::Scenario.new(name: "for_each_real_activities", workflow: WorkflowExecutionWorkflowV2,
            input: { "workflow_run_id" => @run.id }, activities: real_activities(seen))
          [ execute(scenario), seen ]
        end
      end
    end

    def real_activities(seen)
      lock = Mutex.new
      Activities::Workflow.constants.map { |name| Activities::Workflow.const_get(name) }
        .select { |klass| klass < Activities::Base }.to_h do |klass|
        name = Temporalio::Activity::Definition::Info.from_activity(klass).name
        [ name, lambda { |input, _call|
          result = klass.new.execute(input)
          lock.synchronize { seen << "#{name} #{input.to_json} #{result.to_json}" }
          result
        } ]
      end
    end

    # Called from the parent's closed activity: the completions are in the parent's history before this activity's result, so
    # the parent has seen the children close when the activity returns.
    def await_child_completions(count)
      context = Temporalio::Activity::Context.current
      handle = context.client.workflow_handle(context.info.workflow_id)
      200.times do
        done = handle.fetch_history.events.count { |event| event.event_type == :EVENT_TYPE_CHILD_WORKFLOW_EXECUTION_COMPLETED }
        return if done >= count

        sleep 0.05
      end
      raise "fewer than #{count} children completed"
    end

    def cancel_requests(run) = history_events(run, :EVENT_TYPE_REQUEST_CANCEL_EXTERNAL_WORKFLOW_EXECUTION_INITIATED)

    def scheduled_at(run, activity)
      event = run.history.events.find do |e|
        e.event_type == :EVENT_TYPE_ACTIVITY_TASK_SCHEDULED && e.activity_task_scheduled_event_attributes.activity_type.name == activity
      end
      event.event_time.seconds
    end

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
