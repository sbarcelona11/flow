# frozen_string_literal: true

# The executions TemporalHistories records: one per command path worth
# guarding, with activities scripted to the shapes the real ones return.
module TemporalHistoryScenarios
  RUN_ID = 101
  SESSION_MANIFEST = {
    "pull_image" => { "timeout" => 600 },
    "create_container" => { "timeout" => 300 },
    "start_container" => { "timeout" => 300 },
    "exec" => { "timeout" => 300, "await_signal" => "container_finished", "signal_timeout" => 82_800 },
    "cleanup" => { "timeout" => 120, "always" => true, "retry" => { "max_attempts" => 2, "interval" => 5 } }
  }.freeze
  TOOL_MANIFEST = {
    "pull_image" => { "timeout" => 120 },
    "create_container" => { "timeout" => 120 },
    "start_container" => { "timeout" => 120 },
    "exec" => { "timeout" => 300 },
    "cleanup" => { "timeout" => 60, "always" => true }
  }.freeze

  CHILD_RUN_ID = 201
  CHILD_WORKFLOW_ID = "workflow-execution-#{CHILD_RUN_ID}".freeze
  CHILD_READ = { "target" => "mcp_tool", "mcp_server_id" => 3, "tool" => "list_invoices", "arguments" => {}, "effect" => "read" }.freeze

  class << self
    def all
      execution_scenarios + admitted_execution_scenarios + container_scenarios + admitted_container_scenarios
    end

    # An agent step (1, step run 11) reviewed by an approval (2, step run 12) that allows revisions.
    # answers: per step run id, what each poll of it sees in turn; the last answer repeats. Revision
    # attempts come from workflow_start_revision_activity (800 + call) and every other new step run,
    # a reopened approval or a retry, from workflow_create_step_run_activity (900 + call).
    # expire: step run id => the outcome workflow_expire_approval_activity reports.
    def revised_approval(name, answers:, mode: "non_interactive", producer: {}, timeout: 3600, expire: {},
                         failing: [], drive: nil)
      agent = step(1, 11, auto: mode == "non_interactive").merge("kind" => "agent", "kind_config" => {}).merge(producer)
      approval = control_step(2, 12, "approval",
        { "timeout_seconds" => timeout, "on_timeout" => "fail", "allow_edit" => false, "max_revisions" => 3 }, deps: [ 1 ])
      activities = execution_activities(steps: [ agent, approval ], mode: mode, control: true,
        status: status_script(answers),
        complete: ->(input, _call) { failing.include?(input["step_run_id"]) ? failed(input["step_run_id"]) : completed(input["step_run_id"]) })
      activities["workflow_start_revision_activity"] = ->(_input, call) { { "step_run_id" => 800 + call } }
      activities["workflow_expire_approval_activity"] = ->(input, _call) { { "outcome" => expire.fetch(input["step_run_id"], "failed") } }
      scenario(name: name, workflow: Workflows::WorkflowExecutionWorkflowV2, input: { "workflow_run_id" => RUN_ID },
        activities: activities, drive: drive)
    end

    # Step run 11 of run 101 repeats a body over `items` items: item i is run 201 + i, whose one step is step run 21 + i.
    # An item in `failing` fails at once, every other body waits `delay` seconds. started: what start_children answers
    # (a proc of the items and the call). closed: what child_closed answers per child run id (a hash of answers or a
    # proc of input and call). finish: the outcome finish_children reports on each call, the last one repeating.
    def for_each_scenario(workflow, name, outcome: :completed, drive: nil, **options)
      scenario(name: name, workflow: workflow, input: { "workflow_run_id" => RUN_ID }, outcome: outcome, drive: drive,
        activities: for_each_activities(**options))
    end

    def child_run_id(index) = CHILD_RUN_ID + index
    def child_step_run_id(index) = 21 + index

    def finished_session = { "state" => "finished", "step_state" => "running" }
    def control_session(step_state) = { "state" => nil, "step_state" => step_state }
    def revised_session = control_session("waiting_input").merge("decision" => "revised")

    private

    def status_script(answers)
      polls = Hash.new(0)
      lambda { |input, _call|
        sessions = input["step_run_ids"].to_h do |id|
          seen = answers.fetch(id)
          polls[id] += 1
          [ id.to_s, seen[[ polls[id], seen.size ].min - 1] ]
        end
        { "cancelled" => false, "sessions" => sessions }
      }
    end

    def scenario(**) = TemporalHistories::Scenario.new(**)

    def step(id, step_run_id, auto: true, deps: [], on_failure: "fail", max_retries: 0)
      { "step_id" => id, "step_run_id" => step_run_id, "position" => id, "auto_run" => auto,
        "depends_on_step_ids" => deps, "on_failure" => on_failure, "max_retries" => max_retries,
        "skip_policy" => "never" }
    end

    def completed(step_run_id) = { "step_run_id" => step_run_id, "valid" => true }
    def failed(step_run_id) = { "step_run_id" => step_run_id, "valid" => false, "failed" => true }
    def quota_failed(step_run_id) = failed(step_run_id).merge("quota_error" => true)
    def auth_failed(step_run_id) = failed(step_run_id).merge("auth_error" => true)

    def signal_after_wait(name, *args, timer: 1)
      lambda do |driver|
        driver.await_timer(timer)
        driver.signal(name, *args)
      end
    end

    def cancel_after_wait
      lambda do |driver|
        driver.await_timer(1)
        driver.cancel
      end
    end

    # From inside an activity: the signal lands while the activity is still running.
    def signal_own_workflow(name, *args)
      context = Temporalio::Activity::Context.current
      context.client.workflow_handle(context.info.workflow_id).signal(name.to_s, *args)
    end

    def launched(step_run_id) = { "terminal_session_id" => 5000 + step_run_id, "step_run_id" => step_run_id }

    def control_step(id, step_run_id, kind, kind_config, deps: [])
      step(id, step_run_id, deps: deps).merge("kind" => kind, "kind_config" => kind_config)
    end

    def control_activities(expire_outcome: "failed")
      {
        "workflow_open_approval_activity" => lambda { |input, _call|
          { "timeout_seconds" => input["kind_config"]["timeout_seconds"], "on_timeout" => input["kind_config"]["on_timeout"] }
        },
        "workflow_expire_approval_activity" => ->(_input, _call) { { "outcome" => expire_outcome } },
        "workflow_start_wait_activity" => ->(input, _call) { { "seconds" => input["kind_config"]["delay_seconds"] } },
        "workflow_finish_wait_activity" => ->(_input, _call) { { "ok" => true } }
      }
    end

    # Per step run: its first poll sees it still open, every later poll sees `done`.
    def status_by_step_run(open, done)
      polls = Hash.new(0)
      lambda { |input, _call|
        sessions = input["step_run_ids"].to_h do |id|
          polls[id] += 1
          [ id.to_s, polls[id] == 1 ? open.fetch(id) : done.fetch(id) ]
        end
        { "cancelled" => false, "sessions" => sessions }
      }
    end

    def action_activities(start:, states: [], finish: "completed")
      {
        "workflow_start_action_activity" => ->(_input, _call) { start },
        "workflow_action_status_activity" => ->(_input, call) { { "state" => states[[ call, states.size - 1 ].min] } },
        "workflow_finish_action_activity" => ->(_input, _call) { { "outcome" => finish } }
      }
    end

    def execution_activities(steps:, mode:, complete: nil, launch: nil, skip: false, status: nil, reassign: nil,
                             control: false, action: nil)
      activities = {
        "workflow_prepare_step_list_activity" => ->(_input, _call) { steps },
        "workflow_fetch_mode_activity" => ->(_input, _call) { { "mode" => mode } },
        "workflow_update_workflow_run_status_activity" => lambda { |input, _call|
          { "workflow_run_id" => RUN_ID, "state" => input["status"] }
        },
        "workflow_check_skip_activity" => lambda { |_input, _call|
          { "should_skip" => skip, "reason" => ("All required outputs already exist from previous steps" if skip) }
        },
        "workflow_create_step_run_activity" => ->(_input, call) { { "step_run_id" => 900 + call } },
        "workflow_prepare_step_activity" => lambda { |input, _call|
          { "step_run_id" => input["step_run_id"], "step_id" => 1, "workflow_run_id" => RUN_ID }
        },
        "workflow_launch_step_session_activity" => launch || ->(input, _call) { launched(input["step_run_id"]) },
        "workflow_complete_step_activity" => complete || ->(input, _call) { completed(input["step_run_id"]) },
        "workflow_mark_step_skipped_activity" => lambda { |input, _call|
          { "step_run_id" => input["step_run_id"], "state" => "skipped" }
        }
      }
      activities["workflow_step_session_status_activity"] = status if status
      activities["workflow_reassign_run_owner_activity"] = reassign if reassign
      activities.merge!(control_activities) if control
      activities.merge!(action_activities(**action)) if action
      activities
    end

    def execution_scenario(workflow, name, steps:, mode:, drive: nil, **activity_options)
      scenario(name: name, workflow: workflow, input: { "workflow_run_id" => RUN_ID },
        activities: execution_activities(steps: steps, mode: mode, **activity_options), drive: drive)
    end

    def execution_scenarios
      workflow = Workflows::WorkflowExecutionWorkflow
      [
        execution_scenario(workflow, "empty_workflow", steps: [], mode: "non_interactive"),
        execution_scenario(workflow, "skipped_by_condition", steps: [ step(1, 11) ], mode: "non_interactive", skip: true),
        execution_scenario(workflow, "skipped_by_condition_without_step_run",
          steps: [ step(1, nil) ], mode: "non_interactive", skip: true),
        execution_scenario(workflow, "steps_waiting_on_each_other",
          steps: [ step(1, 11, deps: [ 2 ]), step(2, 12, deps: [ 1 ]) ], mode: "non_interactive"),
        execution_scenario(workflow, "auto_steps_in_dependency_order",
          steps: [ step(1, 11), step(2, 12, deps: [ 1 ]) ], mode: "non_interactive",
          drive: lambda { |driver|
            signal_after_wait(:container_finished, 11).call(driver)
            signal_after_wait(:container_finished, 12, timer: 2).call(driver)
          }),
        execution_scenario(workflow, "approved_interactive_step",
          steps: [ step(1, 11, auto: false) ], mode: "interactive", drive: signal_after_wait(:step_completed, 11)),
        execution_scenario(workflow, "skipped_by_user",
          steps: [ step(1, 11, auto: false) ], mode: "interactive", drive: signal_after_wait(:step_skipped, 11)),
        execution_scenario(workflow, "retried_by_user",
          steps: [ step(1, 11, auto: false) ], mode: "interactive",
          drive: lambda { |driver|
            signal_after_wait(:step_retried, { "old_step_run_id" => 11, "new_step_run_id" => 21 }).call(driver)
            signal_after_wait(:step_completed, 21, timer: 2).call(driver)
          }),
        execution_scenario(workflow, "failed_step_retried_by_policy",
          steps: [ step(1, 11, on_failure: "retry", max_retries: 1) ], mode: "non_interactive",
          complete: ->(input, call) { call.zero? ? failed(input["step_run_id"]) : completed(input["step_run_id"]) },
          drive: lambda { |driver|
            signal_after_wait(:container_finished, 11).call(driver)
            signal_after_wait(:container_finished, 900, timer: 2).call(driver)
          }),
        execution_scenario(workflow, "retry_finished_during_launch",
          steps: [ step(1, 11, on_failure: "retry", max_retries: 1) ], mode: "non_interactive",
          complete: ->(input, call) { call.zero? ? failed(input["step_run_id"]) : completed(input["step_run_id"]) },
          launch: lambda { |input, call|
            signal_own_workflow(:container_finished, input["step_run_id"]) if call == 1
            launched(input["step_run_id"])
          },
          drive: signal_after_wait(:container_finished, 11)),
        execution_scenario(workflow, "quota_failure_retried_by_policy",
          steps: [ step(1, 11, on_failure: "retry", max_retries: 1) ], mode: "non_interactive",
          complete: ->(input, call) { call.zero? ? quota_failed(input["step_run_id"]) : completed(input["step_run_id"]) },
          reassign: ->(_input, _call) { { "reassigned" => true } },
          drive: lambda { |driver|
            signal_after_wait(:container_finished, 11).call(driver)
            driver.signal(:container_finished, 900) if driver.await_timer_unless_closed(2)
          }),
        execution_scenario(workflow, "quota_failure_handed_to_team_member",
          steps: [ step(1, 11) ], mode: "non_interactive",
          complete: ->(input, call) { call.zero? ? quota_failed(input["step_run_id"]) : completed(input["step_run_id"]) },
          reassign: ->(_input, _call) { { "reassigned" => true } },
          drive: lambda { |driver|
            signal_after_wait(:container_finished, 11).call(driver)
            driver.signal(:container_finished, 900) if driver.await_timer_unless_closed(2)
          }),
        execution_scenario(workflow, "login_failure_handed_to_team_member",
          steps: [ step(1, 11) ], mode: "non_interactive",
          complete: ->(input, call) { call.zero? ? auth_failed(input["step_run_id"]) : completed(input["step_run_id"]) },
          reassign: ->(_input, _call) { { "reassigned" => true } },
          drive: lambda { |driver|
            signal_after_wait(:container_finished, 11).call(driver)
            driver.signal(:container_finished, 900) if driver.await_timer_unless_closed(2)
          }),
        execution_scenario(workflow, "failed_step_skipped_by_policy",
          steps: [ step(1, 11, on_failure: "skip") ], mode: "non_interactive",
          complete: ->(input, _call) { failed(input["step_run_id"]) },
          drive: signal_after_wait(:container_finished, 11)),
        execution_scenario(workflow, "cancelled_while_waiting",
          steps: [ step(1, 11, auto: false) ], mode: "interactive", drive: signal_after_wait(:workflow_cancelled))
      ]
    end

    # One answer per poll; the last one repeats.
    def session_status(*answers)
      lambda { |_input, call|
        cancelled, sessions = answers[[ call, answers.size - 1 ].min]
        { "cancelled" => cancelled, "sessions" => sessions }
      }
    end

    def session(state, step_state = "running") = { "11" => { "state" => state, "step_state" => step_state } }

    def admitted_execution_scenarios
      workflow = Workflows::WorkflowExecutionWorkflowV2
      [
        execution_scenario(workflow, "empty_workflow", steps: [], mode: "non_interactive"),
        execution_scenario(workflow, "skipped_by_condition", steps: [ step(1, 11) ], mode: "non_interactive", skip: true),
        execution_scenario(workflow, "auto_step_finishes",
          steps: [ step(1, 11) ], mode: "non_interactive",
          status: session_status([ false, session("running") ], [ false, session("finished") ]),
          drive: signal_after_wait(:container_finished, 11)),
        execution_scenario(workflow, "approved_interactive_step",
          steps: [ step(1, 11, auto: false) ], mode: "interactive",
          status: session_status([ false, session("ready") ], [ false, session("ready", "completed") ]),
          drive: signal_after_wait(:step_completed, 11)),
        execution_scenario(workflow, "skipped_by_user",
          steps: [ step(1, 11, auto: false) ], mode: "interactive",
          status: session_status([ false, session("ready") ], [ false, session("ready", "skipped") ]),
          drive: signal_after_wait(:step_skipped, 11)),
        execution_scenario(workflow, "cancelled_while_queued",
          steps: [ step(1, 11) ], mode: "non_interactive",
          status: session_status([ false, session("queued") ], [ true, session("cancelled", "cancelled") ]),
          drive: signal_after_wait(:workflow_cancelled)),
        execution_scenario(workflow, "skip_written_before_its_signal",
          steps: [ step(1, 11, auto: false) ], mode: "interactive",
          status: session_status([ false, session("ready", "skipped") ]),
          drive: ->(driver) { driver.signal(:step_skipped, 11) if driver.await_timer_unless_closed(1) })
      ] + control_step_scenarios(workflow) + action_step_scenarios(workflow) + child_run_scenarios(workflow) +
        for_each_scenarios(workflow)
    end

    def for_each_activities(items:, max_parallel: 2, failing: [], delay: 60, started: nil, closed: {}, finish: %w[completed],
                            node: {})
      parent_steps = [ control_step(1, 11, "run_workflow", { "workflow_id" => 7 }).merge(node) ]
      body = lambda { |index|
        next control_step(1, child_step_run_id(index), "action", CHILD_READ) if failing.include?(index)

        control_step(1, child_step_run_id(index), "wait", { "delay_seconds" => delay })
      }
      first = Array.new(items) { |index| { "index" => index, "child_run_id" => child_run_id(index), "state" => "to_start" } }
      running = lambda { |input, _call|
        { "cancelled" => false, "sessions" => input["step_run_ids"].to_h { |id| [ id.to_s, control_session("running") ] } }
      }
      activities = execution_activities(steps: parent_steps, mode: "non_interactive", control: true, status: running)
      activities["workflow_prepare_step_list_activity"] = lambda { |input, _call|
        input["workflow_run_id"] == RUN_ID ? parent_steps : [ body.call(input["workflow_run_id"] - CHILD_RUN_ID) ]
      }
      activities["workflow_start_action_activity"] = lambda { |input, _call|
        { "mode" => "done", "outcome" => failing.include?(input["step_run_id"] - 21) ? "failed" : "completed" }
      }
      activities["workflow_start_children_activity"] = lambda { |_input, call|
        started ? started.call(first, call) : { "outcome" => nil, "max_parallel" => max_parallel, "items" => first }
      }
      activities["workflow_child_closed_activity"] = lambda { |input, call|
        answer = closed.respond_to?(:call) ? closed.call(input, call) : closed[input["child_run_id"]]
        answer || { "stop" => false, "cancelled" => false }
      }
      activities["workflow_cancel_children_activity"] = ->(_input, _call) { { "cancelled" => 1 } }
      activities["workflow_finish_children_activity"] = ->(_input, call) { { "outcome" => finish[[ call, finish.size - 1 ].min] } }
      activities
    end

    def for_each_scenarios(workflow)
      stop = { "stop" => true, "cancelled" => false }
      both_started = lambda { |driver|
        2.times { |index| driver.workflow("workflow-execution-#{child_run_id(index)}").await_timer(1) }
        driver.signal(:workflow_cancelled)
      }
      retried = lambda { |first, call|
        items = call.zero? ? first.first(2) : [ { "index" => 0, "child_run_id" => child_run_id(0), "state" => "reused" },
                                                 { "index" => 1, "child_run_id" => child_run_id(2), "state" => "to_start" } ]
        { "outcome" => nil, "max_parallel" => 2, "items" => items }
      }
      [
        for_each_scenario(workflow, "for_each_three_items_two_parallel", items: 3),
        for_each_scenario(workflow, "for_each_one_failed_continue", items: 3, failing: [ 1 ], finish: %w[failed]),
        for_each_scenario(workflow, "for_each_fail_fast_cancels_running", items: 3, failing: [ 0 ], finish: %w[failed],
          closed: { child_run_id(0) => stop }),
        for_each_scenario(workflow, "for_each_parent_cancelled", items: 3, finish: %w[cancelled], drive: both_started),
        for_each_scenario(workflow, "for_each_retry_failed_items", items: 2, failing: [ 1 ], finish: %w[failed completed],
          started: retried, node: { "on_failure" => "retry", "max_retries" => 1 }),
        for_each_scenario(workflow, "for_each_empty_list", items: 0),
        for_each_scenario(workflow, "for_each_budget_stop", items: 3, max_parallel: 1, finish: %w[failed],
          closed: { child_run_id(0) => stop })
      ]
    end

    def signal_workflow(id, name, *args)
      Temporalio::Activity::Context.current.client.workflow_handle(id).signal(name.to_s, *args)
    end

    # Cancelling a child through the database is what the real cancel_children does: the child writes its cancelled status
    # and closes before the activity returns, so the cancel request the parent sends afterwards finds it closed.
    def cancel_child_and_wait(id)
      signal_workflow(id, :workflow_cancelled)
      Temporalio::Activity::Context.current.client.workflow_handle(id).result
    end

    # Step run 11 of run 101 runs another workflow; run 201 is its child, one step (step run 21).
    def child_run_activities(body:, started: nil, finish: "completed", cancel: nil, status: nil, action: nil)
      parent_steps = [ control_step(1, 11, "run_workflow", { "workflow_id" => 7 }) ]
      item = { "index" => 0, "child_run_id" => CHILD_RUN_ID, "state" => "to_start" }
      activities = execution_activities(steps: parent_steps, mode: "non_interactive", control: true,
        status: status || lambda { |input, _call|
          { "cancelled" => false, "sessions" => input["step_run_ids"].to_h { |id| [ id.to_s, control_session("running") ] } }
        },
        action: action || { start: { "mode" => "done", "outcome" => "completed" } })
      activities["workflow_prepare_step_list_activity"] = ->(input, _call) { input["workflow_run_id"] == RUN_ID ? parent_steps : [ body ] }
      activities["workflow_start_children_activity"] = ->(_input, _call) { started || { "outcome" => nil, "max_parallel" => 1, "items" => [ item ] } }
      activities["workflow_child_closed_activity"] = ->(_input, _call) { { "stop" => false, "cancelled" => false } }
      activities["workflow_cancel_children_activity"] = lambda { |_input, _call|
        cancel&.call
        { "cancelled" => 1 }
      }
      activities["workflow_finish_children_activity"] = ->(_input, _call) { { "outcome" => finish } }
      activities
    end

    def child_run_scenario(workflow, name, outcome: :completed, drive: nil, **options)
      scenario(name: name, workflow: workflow, input: { "workflow_run_id" => RUN_ID }, outcome: outcome, drive: drive,
        activities: child_run_activities(**options))
    end

    def child_waits(driver) = driver.workflow(CHILD_WORKFLOW_ID).await_timer(1)

    def child_run_scenarios(workflow)
      read_step = control_step(1, 21, "action", CHILD_READ)
      slow = control_step(1, 21, "action", CHILD_READ.merge("effect" => "write"))
      slow_start = { start: { "mode" => "async", "tool_result_id" => 61, "deadline_seconds" => 420 }, states: %w[processing] }
      [
        child_run_scenario(workflow, "run_workflow_child_completed", body: read_step),
        child_run_scenario(workflow, "run_workflow_child_failed", body: read_step, finish: "failed",
          action: { start: { "mode" => "done", "outcome" => "failed" } }),
        child_run_scenario(workflow, "run_workflow_parent_cancelled", body: slow, finish: "cancelled", action: slow_start,
          cancel: -> { cancel_child_and_wait(CHILD_WORKFLOW_ID) },
          drive: lambda { |driver|
            child_waits(driver)
            driver.signal(:workflow_cancelled)
          }),
        child_run_scenario(workflow, "run_workflow_child_approval",
          body: control_step(1, 21, "approval", { "timeout_seconds" => 3600, "on_timeout" => "fail" }),
          status: status_by_step_run({ 21 => control_session("waiting_input") }, { 21 => control_session("completed") }),
          drive: lambda { |driver|
            child_waits(driver)
            driver.workflow(CHILD_WORKFLOW_ID).signal(:step_completed, 21)
          }),
        child_run_scenario(workflow, "run_workflow_refused_before_start", body: read_step,
          started: { "outcome" => "failed" }),
        child_run_scenario(workflow, "run_workflow_child_cancel_request", body: slow, action: slow_start, outcome: :cancelled,
          drive: lambda { |driver|
            child_waits(driver)
            driver.cancel
          })
      ]
    end

    def action_step_scenarios(workflow)
      mcp = { "target" => "mcp_tool", "mcp_server_id" => 3, "tool" => "create_invoice", "arguments" => {}, "effect" => "write" }
      wrapper = { "target" => "wrapper", "tool_id" => 5, "arguments" => {}, "effect" => "write" }
      started = ->(deadline) { { "mode" => "async", "tool_result_id" => 61, "deadline_seconds" => deadline } }
      running = session_status([ false, { "11" => control_session("running") } ])
      [
        execution_scenario(workflow, "mcp_action_completed",
          steps: [ control_step(1, 11, "action", mcp) ], mode: "non_interactive",
          action: { start: { "mode" => "done", "outcome" => "completed" } }),
        execution_scenario(workflow, "wrapper_action_completed",
          steps: [ control_step(1, 11, "action", wrapper) ], mode: "non_interactive", status: running,
          action: { start: started.call(420), states: %w[processing completed] }),
        execution_scenario(workflow, "action_outcome_unknown",
          steps: [ control_step(1, 11, "action", wrapper) ], mode: "non_interactive", status: running,
          action: { start: started.call(60), states: %w[processing], finish: "failed" })
      ]
    end

    def control_step_scenarios(workflow)
      approval = { "timeout_seconds" => 3600, "on_timeout" => "fail" }
      [
        execution_scenario(workflow, "approval_approved",
          steps: [ control_step(1, 11, "approval", approval) ], mode: "non_interactive", control: true,
          status: status_by_step_run({ 11 => control_session("waiting_input") }, { 11 => control_session("completed") }),
          drive: signal_after_wait(:step_completed, 11)),
        execution_scenario(workflow, "approval_expired",
          steps: [ control_step(1, 11, "approval", approval.merge("timeout_seconds" => 60)) ],
          mode: "non_interactive", control: true,
          status: session_status([ false, { "11" => control_session("waiting_input") } ])),
        execution_scenario(workflow, "delayed_wait",
          steps: [ control_step(1, 11, "wait", { "delay_seconds" => 120 }) ], mode: "non_interactive", control: true,
          status: session_status([ false, { "11" => control_session("running") } ])),
        execution_scenario(workflow, "agent_and_approval_in_one_batch",
          steps: [ step(1, 11).merge("kind" => "agent", "kind_config" => {}), control_step(2, 12, "approval", approval) ],
          mode: "non_interactive", control: true,
          status: status_by_step_run(
            { 11 => { "state" => "running", "step_state" => "running" }, 12 => control_session("waiting_input") },
            { 11 => { "state" => "finished", "step_state" => "running" }, 12 => control_session("completed") }
          ),
          drive: lambda { |driver|
            driver.await_timer(2)
            driver.signal(:container_finished, 11)
            driver.signal(:step_completed, 12)
          }),
        revised_approval("approval_revised_then_approved",
          answers: { 11 => [ finished_session ], 12 => [ control_session("waiting_input"), revised_session ],
                     800 => [ finished_session ], 900 => [ control_session("waiting_input"), control_session("completed") ] })
      ]
    end

    def container_state(input)
      { "session_id" => input["session_id"], "container_id" => "container-1", "phase" => input["phase"] }
    end

    def container_scenarios
      workflow = Workflows::ContainerWorkflow
      session_input = { "session_id" => 77, "manifest" => SESSION_MANIFEST }
      phases = ->(input, _call) { container_state(input) }
      [
        scenario(name: "agent_session", workflow: workflow, input: session_input,
          activities: { "container_phase_activity" => phases }, drive: signal_after_wait(:container_finished)),
        scenario(name: "agent_completed_during_exec", workflow: workflow, input: session_input,
          activities: { "container_phase_activity" => lambda { |input, _call|
            input["phase"] == "exec" ? container_state(input).merge("agent_completed" => true) : container_state(input)
          } }),
        scenario(name: "tool_run", workflow: workflow,
          input: { "tool_id" => 5, "tool_result_id" => 6, "project_id" => 3, "parameters" => {}, "timeout" => 300,
                   "manifest" => TOOL_MANIFEST },
          activities: { "container_phase_activity" => lambda { |input, _call|
            input["phase"] == "exec" ? { "tool_result_id" => 6, "exit_code" => 0, "status" => "done" } : {}
          } }),
        scenario(name: "failed_exec", workflow: workflow, input: session_input, outcome: :failed,
          activities: { "container_phase_activity" => lambda { |input, _call|
            if input["phase"] == "exec"
              raise Temporalio::Error::ApplicationError.new("exec failed",
                type: "ContainerService::PhaseError", non_retryable: true)
            end

            container_state(input)
          } }),
        scenario(name: "cancelled_while_running", workflow: workflow, input: session_input, outcome: :cancelled,
          activities: { "container_phase_activity" => phases }, drive: cancel_after_wait)
      ]
    end

    def admitted_container_scenarios
      workflow = Workflows::ContainerWorkflowV2
      input = { "session_id" => 77, "admission_id" => 88, "permit_token" => "permit", "manifest" => SESSION_MANIFEST }
      [
        scenario(name: "admitted_session", workflow: workflow, input: input,
          activities: { "container_admitted_phase_activity" => admitted_phases(cleanup_pending: 1) },
          drive: signal_after_wait(:container_finished)),
        scenario(name: "capacity_wait_and_slow_delete", workflow: workflow, input: input,
          activities: { "container_admitted_phase_activity" =>
            admitted_phases(capacity_waits: 1, cleanup_pending: 2, completed_in_exec: true) }),
        scenario(name: "cancelled_while_running", workflow: workflow, input: input, outcome: :cancelled,
          activities: { "container_admitted_phase_activity" => admitted_phases(cleanup_pending: 1) },
          drive: cancel_after_wait)
      ]
    end

    def admitted_phases(capacity_waits: 0, cleanup_pending: 0, completed_in_exec: false)
      seen = Hash.new(0)
      lambda { |input, _call|
        phase = input["phase"]
        seen[phase] += 1
        next { "capacity_wait" => true } if phase == "create_container" && seen[phase] <= capacity_waits
        next { "cleanup_pending" => true } if phase == "cleanup" && seen[phase] <= cleanup_pending

        state = container_state(input)
        completed_in_exec && phase == "exec" ? state.merge("agent_completed" => true) : state
      }
    end
  end
end
