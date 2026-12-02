# frozen_string_literal: true

require "test_helper"

class StepRunResourceTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing",
                                                      snapshot_tools: [ { "name" => "create_invoice" } ])
    config = { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "create_invoice",
               "arguments" => { "customer" => "c_42" }, "effect" => "write" }
    step = with_feature(:workflow_action_steps, true, company: @company) do
      create(:step, workflow: @workflow, kind: "action", kind_config: config)
    end
    @step_run = create(:step_run, workflow_run: @run, step: step, state: "running")
  end

  test "serialises the latest action call without arguments" do
    ActionCall.create!(step_run: @step_run, target_type: "mcp_tool", mcp_server: @server, tool_name: "create_invoice",
                       effect: "read", arguments: { "customer" => "c_42" }, attempted_at: 5.seconds.ago,
                       config_item_names: [ "BILLING_KEY" ]).finish!(outcome: "failed", error: "first")
    latest = ActionCall.create!(step_run: @step_run, target_type: "mcp_tool", mcp_server: @server,
                                tool_name: "create_invoice", effect: "write", arguments: { "customer" => "c_42" },
                                attempted_at: 2.seconds.ago, config_item_names: [ "BILLING_KEY" ])
    latest.finish!(outcome: "unknown", error: "Timed out")
    @step_run.mark_failed!("Timed out", error_category: :action_outcome_unknown)

    json = StepRunResource.new(@step_run.reload).to_h
    call = json["actionCall"]

    assert_equal({ "targetType" => "mcp_tool", "serverName" => "Billing", "toolName" => "create_invoice",
                   "effect" => "write", "outcome" => "unknown", "durationMs" => latest.duration_ms,
                   "error" => "Timed out" }, call)
    assert_equal "action_outcome_unknown", json["errorCategory"]
    assert_no_match(/BILLING_KEY|digest|c_42/, call.to_json)
  end

  test "exposes the branch verdict of a condition and null without one" do
    assert_nil StepRunResource.new(@step_run).to_h["branchVerdict"]

    @step_run.update!(branch_verdict: "else")

    assert_equal "else", StepRunResource.new(@step_run.reload).to_h["branchVerdict"]
  end

  test "an action that has not called yet, and any other step, has no action call" do
    assert_nil StepRunResource.new(@step_run).to_h["actionCall"]
    assert_nil StepRunResource.new(create(:step_run, workflow_run: @run)).to_h["actionCall"]
  end

  test "a Wrapper call names the Wrapper" do
    tool = create(:tool, scope: @project, display_name: "Ship Parcel")
    ActionCall.create!(step_run: @step_run, target_type: "wrapper", tool: tool, tool_name: tool.name, effect: "write",
                       arguments: {}, attempted_at: Time.current)

    call = StepRunResource.new(@step_run.reload).to_h["actionCall"]

    assert_equal [ "wrapper", nil, "Ship Parcel", nil ], call.values_at("targetType", "serverName", "toolName", "outcome")
  end

  test "a REST call names its connector, method and path, and keeps the operation name once it is deleted" do
    operation = create(:api_operation, api_connector: create(:api_connector, scope: @project, name: "Payments"),
                                       name: "list_charges", path: "/charges")
    ActionCall.create!(step_run: @step_run, target_type: "rest_operation", api_operation: operation,
                       tool_name: operation.name, effect: "read", arguments: {}, attempted_at: Time.current)

    call = StepRunResource.new(@step_run.reload).to_h["actionCall"]
    assert_equal [ "rest_operation", "Payments", "GET /charges" ], call.values_at("targetType", "serverName", "toolName")
    assert_equal "Payments · GET /charges", ActionCall.sole.target_label

    operation.destroy!

    assert_equal "the REST connector · list_charges", ActionCall.sole.target_label
  end

  test "a capped step run carries its cap and the spend the caller computed, and no budget otherwise" do
    @step_run.update!(budget_cents: 100)
    uncapped = create(:step_run, workflow_run: @run)

    capped = StepRunResource.new(@step_run, params: { budget_spend: { @step_run.step_id => 42 } }).to_h

    assert_equal [ 100, 42 ], capped.values_at("budgetCents", "budgetSpentCents")
    assert_equal [ nil, nil, nil ], StepRunResource.new(uncapped).to_h.values_at("budgetCents", "budgetSpentCents", "budgetStop")
  end

  test "a capped step run with no spend yet shows zero spent" do
    @step_run.update!(budget_cents: 100)

    assert_equal 0, StepRunResource.new(@step_run, params: { budget_spend: {} }).to_h["budgetSpentCents"]
  end

  test "a budget stop exposes the scope, cap and spend and nothing else of the marker" do
    session = create(:terminal_session, :failed, user: @user, project: @project, metadata: {
      TerminalSession::BUDGET_STOP_KEY => { "scope" => "step", "cap_cents" => 100, "spent_cents" => 102,
                                            "at" => Time.current.iso8601, "internal" => "x" }
    })
    @step_run.update!(terminal_session: session, budget_cents: 100)

    stop = StepRunResource.new(@step_run.reload).to_h["budgetStop"]

    assert_equal({ "scope" => "step", "capCents" => 100, "spentCents" => 102 }, stop)
  end

  test "the latest action job exposes its state, deadline, polls and whether it is queued" do
    assert_nil StepRunResource.new(@step_run).to_h["actionJob"]
    create(:action_job, step_run: @step_run, state: "failed", polls: 9)
    deadline = 20.minutes.from_now.change(usec: 0)
    create(:action_job, step_run: @step_run, state: "queued", polls: 2, deadline_at: deadline)

    job = StepRunResource.new(@step_run.reload).to_h["actionJob"]

    assert_equal [ "queued", 2, true ], [ job["state"], job["polls"], job["queued"] ]
    assert_equal deadline, job["deadlineAt"].to_time
  end

  test "carries the review decision and the revision link and feedback, and nulls without one" do
    assert_nil StepRunResource.new(@step_run).to_h["decision"]
    assert_nil StepRunResource.new(@step_run).to_h["revisionOfStepRunId"]

    earlier = create(:step_run, workflow_run: @run, step: @step_run.step, state: "completed")
    revised = create(:step_run, workflow_run: @run, step: @step_run.step, state: "running",
                                decision: "revised", revision_instruction: "Shorter",
                                revision_of_step_run_id: earlier.id)
    hash = StepRunResource.new(revised).to_h

    assert_equal "revised", hash["decision"]
    assert_equal "Shorter", hash["revisionInstruction"]
    assert_equal earlier.id, hash["revisionOfStepRunId"]
  end

  test "the loop summary counts items by state and links each run" do
    body = create(:workflow, scope: @project, name: "Client report",
                             config: { "inputs" => [ { "name" => "item", "label" => "Client", "type" => "aixle/record@1", "required" => true } ] })
    node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, name: "Each client", kind: "run_workflow", position: 90,
                      kind_config: { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.clients" } } })
      end
    end
    node_run = create(:step_run, workflow_run: @run, step: node)
    keys = [ "a" * 100, "Beta", "Cy", "Dee", "Eve", "Fay", "Gus", "Hal", "Ivy" ]
    node_run.update_columns(loop_items: keys.each_with_index.map do |key, index|
      { "index" => index, "key" => key, "value" => { "id" => index }, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil }
    end)
    node_run.loop_items[6].merge!("not_started" => true)
    node_run.loop_items[7].merge!("stop" => "budget")
    node_run.update_columns(loop_items: node_run.loop_items)
    child = lambda do |index, state|
      create(:workflow_run, *state, workflow: body, project: @project, user: @user, parent_step_run: node_run,
                                   root_run_id: @run.id, source: "parent_step", item_index: index, item_key: keys[index])
    end
    done = child.call(0, :completed)
    child.call(1, :failed)
    child.call(2, :running)
    approving = child.call(3, :running)
    create(:step_run, workflow_run: approving, step: create(:step, workflow: body, position: 1), state: "waiting_input")
    child.call(4, :cancelled)
    child.call(5, nil)

    summary = StepRunResource.new(node_run.reload).to_h["loopSummary"]

    assert_equal({ "total" => 9, "completed" => 1, "failed" => 2, "running" => 1, "waiting" => 1, "notStarted" => 3, "cancelled" => 1 },
                 summary.except("items"))
    assert_equal %w[completed failed running waiting cancelled not_started not_started not_started failed], summary["items"].pluck("status")
    assert_equal (0..8).to_a, summary["items"].pluck("index")
    assert_equal "#{"a" * 77}...", summary["items"].first["key"]
    assert_equal [ done.id, nil ], [ summary["items"][0]["runId"], summary["items"][6]["runId"] ]
    assert_equal "/company/#{@company.slug}/projects/#{@project.id}/workflow_runs/#{done.id}", summary["items"][0]["runPath"]
    assert_nil summary["items"][6]["runPath"]
    assert_nil StepRunResource.new(@step_run).to_h["loopSummary"]
  end

  test "a Run a workflow step run without a loop snapshot reads no project or company for its summary" do
    body = create(:workflow, scope: @project, name: "Client report")
    node = with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        create(:step, workflow: @workflow, name: "Run it", kind: "run_workflow", position: 90, kind_config: { "workflow_id" => body.id })
      end
    end
    node_run = StepRun.find(create(:step_run, workflow_run: @run, step: node).id)
    node_run.step
    queries = []
    subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| queries << payload[:sql] }

    summary = StepRunResource.new(node_run).to_h["loopSummary"]
    ActiveSupport::Notifications.unsubscribe(subscriber)

    assert_nil summary
    assert_empty queries.grep(/FROM "(projects|companies)"/)
  end
end
