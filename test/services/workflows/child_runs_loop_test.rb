# frozen_string_literal: true

require "test_helper"

# ChildRuns for a For each node: one child per item of the snapshot, what is remembered per item, and what finish makes of them.
class Workflows::ChildRunsLoopTest < ActiveSupport::TestCase
  ChildRuns = Workflows::ChildRuns

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true },
               { "name" => "client", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = enabled do
      create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                    kind_config: { "workflow_id" => @body.id, "inputs" => { "client" => { "literal" => "Acme" } },
                                   "for_each" => { "items" => { "context" => "input.list" }, "item_key" => "id", "max_parallel" => 2 } })
    end
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def write_list(list) = @run.update_columns(shared_context: @run.shared_context.merge("input" => { "list" => list }))

  def start(list = nil)
    write_list(list) if list
    enabled { ChildRuns.start(@node_run.reload) }
  end

  def items = @node_run.reload.loop_items

  # A key of its own, but a record the child's input refuses (a reserved name).
  def bad(id) = { "id" => id, "$x" => 1 }

  def child(index) = @node_run.child_runs.find_by!(item_index: index)

  def spend(run, cents)
    session = create(:terminal_session, :agent_session, project: @project, user: @user)
    UsageStatistic.create!(terminal_session: session, cost_cents: cents)
    create(:step_run, workflow_run: run, step: create(:step, workflow: @parent, position: 50 + Step.count), terminal_session: session)
  end

  test "one child per item, with the item and the mapped inputs, and the node's parallelism" do
    result = start([ { "id" => "a", "n" => 1 }, { "id" => "b", "n" => 2 } ])

    assert_equal 2, result["max_parallel"]
    assert_nil result["outcome"]
    assert_equal [ [ 0, "to_start" ], [ 1, "to_start" ] ], result["items"].map { |item| item.values_at("index", "state") }
    assert_equal [ child(0).id, child(1).id ], result["items"].pluck("child_run_id")
    assert_equal [ { "id" => "a", "n" => 1 }, "Acme", "a" ], [ child(0).shared_context.dig("input", "item"), child(0).shared_context.dig("input", "client"), child(0).item_key ]
    assert_equal [ 1, "b" ], [ child(1).item_index, child(1).item_key ]
    assert_equal "running", @node_run.reload.state
  end

  test "what start returns names runs and states, never an item or its key" do
    result = start([ { "id" => "SECRET-KEY", "note" => "SECRET-VALUE" } ])

    assert_not_includes result.to_json, "SECRET"
  end

  test "each item remembers its run and the body's version" do
    start([ { "id" => "a" }, { "id" => "b" } ])

    assert_equal [ child(0).id, child(1).id ], items.pluck("run_id")
    assert_equal [ @body.reload.current_version_number ] * 2, items.pluck("body_version")
    assert_operator @body.current_version_number, :>=, 1
    assert_equal [ nil, nil ], items.pluck("error")
  end

  test "a re-delivered start creates nothing twice and reads the snapshot, not the list" do
    first = start([ { "id" => "a" } ])
    write_list([ { "id" => "other" }, { "id" => "more" } ])

    assert_no_difference("WorkflowRun.count") { assert_equal first, start }
    assert_equal [ "a" ], items.pluck("key")
  end

  test "an item that has started is reused, not created again" do
    start([ { "id" => "a" } ])
    child(0).update_columns(state: "running")

    assert_no_difference("WorkflowRun.count") { assert_equal "reused", start.dig("items", 0, "state") }
  end

  test "a refused item keeps its own refusal when a later item starts" do
    result = start([ bad("SECRET-ITEM"), { "id" => "b" } ])

    assert_equal %w[refused to_start], result["items"].pluck("state")
    assert_nil result.dig("items", 0, "child_run_id")
    assert_equal "Item: keys must not start with $ or __", items.first["error"]
    assert_nil items.second["error"]
    assert_equal child(1).id, items.second["run_id"]
    assert_nil @node_run.reload.error_message, "the node's own message is not used for an item's refusal"
    assert_not_includes items.first["error"], "SECRET-ITEM"
  end

  test "a retried item that now starts clears only its own refusal" do
    start([ bad("one"), { "id" => "b" }, bad("two") ])
    snapshot = items
    snapshot[0]["value"] = { "id" => "one" }
    @node_run.update_columns(loop_items: snapshot)

    result = start

    assert_equal %w[to_start to_start refused], result["items"].pluck("state")
    assert_nil items[0]["error"]
    assert_equal "Item: keys must not start with $ or __", items[2]["error"]
  end

  test "an input that can't be read refuses every item and names the input" do
    @node.update_columns(kind_config: @node.kind_config.merge("inputs" => { "client" => { "output" => { "step" => @node.id, "file" => "none.txt" } } }))

    result = start([ { "id" => "a" }, { "id" => "b" } ])

    assert_equal %w[refused refused], result["items"].pluck("state")
    assert_equal 0, @node_run.child_runs.count
    assert(items.all? { |entry| entry["error"].start_with?("client: the file none.txt is not available") })
  end

  test "an input mapped from a context path through a text refuses every item and names the input" do
    @node.update_columns(kind_config: @node.kind_config.merge("inputs" => { "client" => { "context" => "period.week_start.day" } }))
    @run.update_columns(shared_context: @run.shared_context.merge("period" => { "week_start" => "2026-11-23" }))

    result = start([ { "id" => "a" } ])

    assert_equal %w[refused], result["items"].pluck("state")
    assert_equal "client: the context key period.week_start.day is not available", items.first["error"]
  end

  test "a list over the cap fails the node and starts nothing" do
    result = start(30.times.map { |i| { "id" => i } })

    assert_equal({ "outcome" => "failed", "max_parallel" => 1, "items" => [] }, result)
    assert_equal 0, @node_run.child_runs.count
    assert_predicate @node_run.reload, :failed?
  end

  test "when the root cap is already spent no item starts and the node fails on budget" do
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)

    result = start([ { "id" => "a" }, { "id" => "b" } ])

    assert_equal "failed", result["outcome"]
    assert_equal 0, @node_run.child_runs.count
    node = @node_run.reload
    assert_equal [ "failed", "budget_exceeded" ], [ node.state, node.error_category ]
    assert_match(/\ABudget exceeded: .*so it was not started again\./, node.error_message)
    assert_equal "budget_exceeded", @run.reload.failure_reason
    assert_equal [ true, true ], items.map { |entry| entry["error"].start_with?("Budget exceeded:") }
  end

  test "a retry stops starting items once the root cap is spent, keeping the ones that started" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    WorkflowRun.where(parent_step_run_id: @node_run.id, item_index: [ 1, 2 ]).delete_all
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)

    result = start

    assert_equal [ [ "to_start", child(0).id ], [ "not_started", nil ], [ "not_started", nil ] ], result["items"].map { |item| item.values_at("state", "child_run_id") }
    assert_equal [ nil, true, true ], items.map { |entry| entry["error"]&.start_with?("Budget exceeded:") }
    assert_predicate @node_run.reload, :running?
  end

  test "finish completes only when every item completed" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    child(0).update_columns(state: "completed")
    child(1).update_columns(state: "completed")

    assert_equal({ "outcome" => "completed" }, ChildRuns.finish(@node_run.reload))
    assert_predicate @node_run.reload, :completed?
  end

  test "finish fails the node when an item failed, was refused or never started, counting each" do
    start([ { "id" => "a" }, bad("refused"), { "id" => "c" }, { "id" => "d" } ])
    child(0).update_columns(state: "completed")
    child(2).update_columns(state: "failed")
    child(3).update_columns(state: "completed")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "2 of 4 items failed.", @node_run.reload.error_message
    assert_nil @node_run.error_category
  end

  test "an item whose child never ran or is still open is not a completed item" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    child(0).update_columns(state: "completed")
    child(1).update_columns(state: "running")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "2 of 3 items failed.", @node_run.reload.error_message
    assert_equal %w[completed running pending], @node_run.child_runs.order(:item_index).pluck(:state)
  end

  test "finish reports a budget stop as budget exceeded" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    WorkflowRun.where(parent_step_run_id: @node_run.id, item_index: 1).delete_all
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)
    start
    child(0).update_columns(state: "completed")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal [ "1 of 2 items failed.", "budget_exceeded" ], @node_run.reload.values_at(:error_message, :error_category)
  end

  test "finish for a node whose list was never read fails it instead of completing it" do
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_match(/ended refused/, @node_run.reload.error_message)
  end

  test "a cancelled stop ends the node cancelled" do
    start([ { "id" => "a" } ])

    assert_equal({ "outcome" => "cancelled" }, ChildRuns.finish(@node_run.reload, stopped: "cancelled"))
  end

  test "the single-node path still keeps its refusal in the node's message" do
    @node.update_columns(kind_config: @node.kind_config.except("for_each").merge("inputs" => { "client" => { "output" => { "step" => @node.id, "file" => "x.txt" } } }))

    result = start

    assert_equal "refused", result.dig("items", 0, "state")
    assert_match(/\Aclient: the file x.txt is not available/, @node_run.reload.error_message)
    assert_nil @node_run.loop_items
  end
end
