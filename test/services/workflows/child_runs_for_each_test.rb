# frozen_string_literal: true

require "test_helper"

class Workflows::ChildRunsForEachTest < ActiveSupport::TestCase
  ChildRuns = Workflows::ChildRuns

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = enabled { create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil, kind_config: node_config) }
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
  end

  def node_config(**settings)
    { "workflow_id" => @body.id, "output_name" => "reports",
      "collect" => [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ],
      "for_each" => { "items" => { "context" => "input.list" }, "item_key" => "id", "max_parallel" => 2 }.merge(settings.stringify_keys) }
  end

  def settings(**changes) = @node.update_columns(kind_config: node_config(**changes))

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def write_list(list, run: @run) = run.update_columns(shared_context: run.shared_context.merge("input" => { "list" => list }))

  def start(list = nil, step_run: @node_run, run: @run)
    write_list(list, run: run) if list
    enabled { ChildRuns.start(step_run.reload) }
  end

  def child(index, step_run: @node_run) = step_run.child_runs.find_by!(item_index: index)

  def items(step_run = @node_run) = step_run.reload.loop_items

  def close(child, state, file: "# Report for #{child.item_index}")
    write_run = child.step_runs.find_by!(step_id: @write.id)
    write_run.update_columns(state: "completed")
    if state == "completed" && file
      child.workflow_run_assets.create!(name: "report.md", produced_by_step_run: write_run, content_type: "text/markdown", file_size: file.bytesize,
                                        s3_key: "workflow_runs/#{child.id}/steps/#{write_run.id}/report.md", file: StringIO.new(file))
    end
    child.update_columns(state: state)
    child
  end

  def items_json(step_run = @node_run, folder: "reports")
    asset = step_run.workflow_run.workflow_run_assets.find_by!(name: "#{folder}/items.json", produced_by_step_run_id: step_run.id)
    JSON.parse(asset.file.read)
  end

  def spend(run, cents)
    session = create(:terminal_session, :agent_session, project: @project, user: @user)
    UsageStatistic.create!(terminal_session: session, cost_cents: cents)
    create(:step_run, workflow_run: run, step: create(:step, workflow: @parent, position: 50 + Step.count), terminal_session: session)
  end

  def retry_attempt(step_run = @node_run)
    step_run.update_columns(state: "failed")
    StepRun.next_attempt!(workflow_run: step_run.workflow_run, step: step_run.step)
  end

  def retried_run(first = @run)
    first.update_columns(state: "failed")
    run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :retry, retried_from: first)
    assert run.persisted?, run.errors.full_messages.to_sentence
    [ run, run.step_runs.find_by!(step_id: @node.id) ]
  end

  def states(result) = result["items"].pluck("state")

  test "continue runs every item and fails the node when one failed, still writing what was collected" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    close(child(2), "completed")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "1 of 3 items failed.", @node_run.reload.error_message
    assert_equal %w[completed failed completed], items_json.pluck("status")
    assert_equal [ "# Report for 0", nil, "# Report for 2" ], JSON.parse(@run.workflow_run_assets.find_by!(name: "reports/report.md.json").file.read).pluck("file")
  end

  test "a retry starts only the items that did not complete and keeps the finished child" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    done = close(child(0), "completed")
    close(child(1), "failed")
    attempt = retry_attempt
    write_list([ { "id" => "changed" } ])

    assert_difference("WorkflowRun.count", 1) { assert_equal %w[reused to_start], states(start(step_run: attempt)) }
    assert_equal done.id, start(step_run: attempt).dig("items", 0, "child_run_id")
    assert_equal %w[a b], items(attempt).pluck("key")
    assert_equal [ @node_run.id, nil ], items(attempt).pluck("reused_from")
    assert_equal [ 1 ], attempt.child_runs.pluck(:item_index)
  end

  test "a retry that finishes reports the kept child's output and the new child's" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    done = close(child(0), "completed")
    close(child(1), "cancelled")
    attempt = retry_attempt
    start(step_run: attempt)
    close(child(1, step_run: attempt), "completed")

    assert_equal({ "outcome" => "completed" }, ChildRuns.finish(attempt.reload))
    rows = items_json(attempt)
    assert_equal %w[completed completed], rows.pluck("status")
    assert_equal [ done.id, child(1, step_run: attempt).id ], rows.pluck("run_id")
    assert_equal [ "# Report for 0", "# Report for 1" ], rows.map { |row| row.dig("outputs", "report.md") }
  end

  test "a retry never reuses an item whose child did not complete, and never starts a second child beside one still open" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" }, { "id" => "d" } ])
    close(child(0), "failed")
    close(child(1), "cancelled")
    child(2).update_columns(state: "running")
    child(3).update_columns(state: "paused")
    attempt = retry_attempt

    assert_difference("WorkflowRun.count", 2) { assert_equal %w[to_start to_start refused refused], states(start(step_run: attempt)) }
    assert_equal [ 0, 1 ], attempt.child_runs.order(:item_index).pluck(:item_index)
    assert_equal "Item 3 is still running from an earlier attempt, so it was not started again.", items(attempt)[2]["error"]
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(attempt.reload))
  end

  test "an item still open in the retried run is not started a second time either" do
    start([ { "id" => "a" } ])
    child(0).update_columns(state: "running")
    second, second_node = retried_run

    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
    assert_empty second_node.child_runs
  end

  test "a whole-run retry reuses items through a run that failed before the loop" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    done = close(child(0), "completed")
    close(child(1), "failed")
    second, = retried_run
    third, third_node = retried_run(second)

    result = start([ { "id" => "a" }, { "id" => "b" } ], step_run: third_node, run: third)

    assert_equal %w[reused to_start], states(result)
    assert_equal done.id, result.dig("items", 0, "child_run_id")
    assert_equal @node_run.id, items(third_node).first["reused_from"]
  end

  test "a body that is still at version 0 is reused after its first child launched" do
    @body.update_columns(current_version_number: 0)
    start([ { "id" => "a" } ])
    Versions.ensure_baseline!(@body.reload)
    close(child(0), "completed")
    second, second_node = retried_run

    assert_equal %w[reused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  test "without an item_key a reordered list reuses each completed item by its value" do
    settings(item_key: nil)
    start([ { "n" => 1 }, { "n" => 2 }, { "n" => 3 } ])
    close(child(0), "completed")
    close(child(1), "completed")
    close(child(2), "failed")
    second, second_node = retried_run

    result = start([ { "n" => 3 }, { "n" => 2 }, { "n" => 1 } ], step_run: second_node, run: second)

    assert_equal %w[to_start reused reused], states(result)
    assert_equal [ child(1).id, child(0).id ], result["items"].last(2).pluck("child_run_id")
  end

  test "without an item_key two equal items match two completed children, not one" do
    settings(item_key: nil)
    start([ { "n" => 1 }, { "n" => 1 } ])
    close(child(0), "completed")
    close(child(1), "failed")
    second, second_node = retried_run

    assert_equal %w[reused to_start], states(start([ { "n" => 1 }, { "n" => 1 } ], step_run: second_node, run: second))

    close(child(1, step_run: second_node), "failed")
    both, both_node = retried_run(second)
    assert_equal %w[reused to_start], states(start([ { "n" => 1 }, { "n" => 1 } ], step_run: both_node, run: both))
    assert_equal child(0).id, items(both_node).first["run_id"]
  end

  test "an item with no key and an equal value but a new body version runs again" do
    settings(item_key: nil)
    start([ { "n" => 1 } ])
    close(child(0), "completed")
    @write.update_columns(instructions: "Changed #{SecureRandom.hex(3)}")
    second, second_node = retried_run

    assert_equal %w[to_start], states(start([ { "n" => 1 } ], step_run: second_node, run: second))
  end

  test "a completed child without a collected output is a failed item and gets no output entry" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "completed", file: nil)

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "1 of 2 items failed.", @node_run.reload.error_message
    assert_equal %w[completed failed], items_json.pluck("status")
    assert_equal [ { "index" => 0, "key" => "a", "file" => "# Report for 0" }, { "index" => 1, "key" => "b", "file" => nil } ],
                 JSON.parse(@run.workflow_run_assets.find_by!(name: "reports/report.md.json").file.read)
  end

  test "a completed child whose stored file is gone is a failed item, not an error" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    child(0).workflow_run_assets.sole.file.delete

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal %w[failed], items_json.pluck("status")
  end

  test "items.json says which items were reused from another run" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    attempt = retry_attempt
    start(step_run: attempt)
    close(child(1, step_run: attempt), "completed")
    ChildRuns.finish(attempt.reload)

    assert_equal [ true, false ], items_json(attempt).pluck("reused")
  end

  test "an equal number written 1e15 or 1000000000000000, and 1 or 1.0, is the same value" do
    start([ { "id" => "a", "n" => 1_000_000_000_000_000 }, { "id" => "b", "n" => 1 }, { "id" => "c", "n" => 1.5 } ])
    3.times { |index| close(child(index), "completed") }
    second, second_node = retried_run
    source = create(:step, workflow: @parent, name: "Source", position: 60, output_asset_specs: [ { "name" => "list.json" } ])
    source_run = create(:step_run, workflow_run: second, step: source, state: "completed")
    text = %([{"id":"a","n":1e15},{"id":"b","n":1.0},{"id":"c","n":1.6}])
    second.workflow_run_assets.create!(name: "list.json", produced_by_step_run: source_run, content_type: "application/json", file_size: text.bytesize,
                                       s3_key: "workflow_runs/#{second.id}/steps/#{source_run.id}/list.json", file: StringIO.new(text))
    @node.update_columns(kind_config: node_config(items: { "output" => { "step" => source.id, "file" => "list.json" } }))

    assert_equal %w[reused reused to_start], states(enabled { ChildRuns.start(second_node.reload) })
  end

  test "two children failing one after the other mark only the first as the failing item" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(1), "failed")
    close(child(0), "failed")
    enabled { ChildRuns.closed(@node_run.reload, child(1).id) }
    enabled { ChildRuns.closed(@node_run.reload, child(0).id) }

    assert_equal [ nil, "fail_fast", nil ], items.pluck("stop")
  end

  test "a closed run's retry reuses a completed item only when key, value and body version match" do
    start([ { "id" => "a", "n" => 1 }, { "id" => "b", "n" => 1 } ])
    done = close(child(0), "completed")
    close(child(1), "failed")
    second, second_node = retried_run

    result = start([ { "id" => "a", "n" => 1 }, { "id" => "b", "n" => 2 } ], step_run: second_node, run: second)

    assert_equal %w[reused to_start], states(result)
    assert_equal done.id, result.dig("items", 0, "child_run_id")
    assert_equal @node_run.id, items(second_node).first["reused_from"]
    assert_equal [ Workflows::BodyFingerprint.of(@body.reload) ], items(second_node).pluck("body_fingerprint").first(1)
    assert_empty second_node.child_runs.where(item_index: 0)
  end

  test "a changed value or a different key is not reused" do
    start([ { "id" => "a", "n" => 1 } ])
    close(child(0), "completed")
    second, second_node = retried_run
    assert_equal %w[to_start], states(start([ { "id" => "a", "n" => 2 } ], step_run: second_node, run: second))

    third, third_node = retried_run(second)
    assert_equal %w[to_start], states(start([ { "id" => "z", "n" => 1 } ], step_run: third_node, run: third))
  end

  test "a value that differs only in key order is the same value, and a different number is not" do
    start([ { "id" => "a", "x" => 1, "y" => 2 } ])
    close(child(0), "completed")
    same, same_node = retried_run
    assert_equal %w[reused], states(start([ { "y" => 2, "id" => "a", "x" => 1 } ], step_run: same_node, run: same))

    other, other_node = retried_run(same)
    assert_equal %w[to_start], states(start([ { "id" => "a", "x" => 1.5, "y" => 2 } ], step_run: other_node, run: other))
  end

  test "a new body version makes every item run again" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "completed")
    @write.update_columns(instructions: "Changed #{SecureRandom.hex(3)}")
    second, second_node = retried_run

    assert_equal %w[to_start to_start], states(start([ { "id" => "a" }, { "id" => "b" } ], step_run: second_node, run: second))
  end

  test "a run of another project named in the retried run's items is not reused" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    other_project = create(:project, company: @company, owner: @user)
    foreign = create(:workflow_run, workflow: @body, project: other_project, user: @user, state: "completed")
    marked = items
    marked[0]["run_id"] = foreign.id
    @node_run.update_columns(loop_items: marked)
    child(0).destroy!
    second, second_node = retried_run

    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  test "a closed run's retry does not reuse a failed item" do
    start([ { "id" => "a" } ])
    close(child(0), "failed")
    second, second_node = retried_run

    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  def open_item_run(index = 0, state: "running") = child(index).tap { |run| run.update_columns(state: state) }

  test "an item left open is refused again in the attempt after, and reused once it completed" do
    start([ { "id" => "a" } ])
    open_item_run
    second = retry_attempt
    assert_equal %w[refused], states(start(step_run: second))

    third = retry_attempt(second)
    assert_no_difference("WorkflowRun.count") { assert_equal %w[refused], states(start(step_run: third)) }
    assert_empty third.child_runs

    close(child(0), "completed")
    fourth = retry_attempt(third)
    result = nil
    assert_no_difference("WorkflowRun.count") { result = start(step_run: fourth) }
    assert_equal %w[reused], states(result)
    assert_equal [ child(0).id ], result["items"].pluck("child_run_id")
    assert_equal child(0).id, items(fourth).first["run_id"]
    assert_equal [ Workflows::BodyFingerprint.of(@body.reload) ], items(fourth).pluck("body_fingerprint")
  end

  test "an item left open that completed before the next attempt began is reused at once" do
    start([ { "id" => "a" } ])
    open_item_run
    second = retry_attempt
    start(step_run: second)
    close(child(0), "completed")

    assert_equal %w[reused], states(start(step_run: retry_attempt(second)))
  end

  test "an earlier child that completes between the snapshot and the start is reused, not run again" do
    start([ { "id" => "a" } ])
    open_item_run
    second = retry_attempt
    enabled { Workflows::LoopItems.snapshot!(second.reload, body_fingerprint: Workflows::BodyFingerprint.of(@body.reload)) }
    close(child(0), "completed")

    result = nil
    assert_no_difference("WorkflowRun.count") { result = start(step_run: second) }
    assert_equal %w[reused], states(result)
    assert_equal child(0).id, items(second).first["run_id"]
  end

  test "an earlier child that failed between the snapshot and the start is run again" do
    start([ { "id" => "a" } ])
    open_item_run
    second = retry_attempt
    enabled { Workflows::LoopItems.snapshot!(second.reload, body_fingerprint: Workflows::BodyFingerprint.of(@body.reload)) }
    close(child(0), "failed")

    assert_difference("WorkflowRun.count", 1) { assert_equal %w[to_start], states(start(step_run: second)) }
  end

  test "a child left open in a run that was retried blocks every later retry until it completed" do
    start([ { "id" => "a" } ])
    open_item_run
    second, second_node = retried_run
    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))

    third, third_node = retried_run(second)
    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: third_node, run: third))
    assert_empty third_node.child_runs

    close(child(0), "completed")
    fourth, fourth_node = retried_run(third)
    assert_equal %w[reused], states(start([ { "id" => "a" } ], step_run: fourth_node, run: fourth))
    assert_equal child(0).id, items(fourth_node).first["run_id"]
  end

  test "an open child whose item changed is not kept when it completes, the changed item runs" do
    start([ { "id" => "a", "n" => 1 } ])
    open_item_run
    second, second_node = retried_run
    list = [ { "id" => "a", "n" => 2 } ]
    write_list(list, run: second)
    enabled { Workflows::LoopItems.snapshot!(second_node.reload, body_fingerprint: Workflows::BodyFingerprint.of(@body.reload)) }
    close(child(0), "completed")

    assert_difference("WorkflowRun.count", 1) { assert_equal %w[to_start], states(start(step_run: second_node, run: second)) }
    assert_equal [ nil ], items(second_node).pluck("reused_from")
  end

  test "a changed item whose earlier child completed later still runs in the attempt after" do
    start([ { "id" => "a", "n" => 1 } ])
    open_item_run
    second, second_node = retried_run
    start([ { "id" => "a", "n" => 2 } ], step_run: second_node, run: second)
    close(child(0), "completed")
    attempt = retry_attempt(second_node)

    assert_difference("WorkflowRun.count", 1) { assert_equal %w[to_start], states(start(step_run: attempt, run: second)) }
    assert_equal [ nil ], items(attempt).pluck("reused_from")
  end

  test "an item reused once its open child completed keeps the version that child ran" do
    start([ { "id" => "a" } ])
    open_item_run
    version = Workflows::BodyFingerprint.of(@body.reload)
    second = retry_attempt
    enabled { Workflows::LoopItems.snapshot!(second.reload, body_fingerprint: version) }
    close(child(0), "completed")
    start(step_run: second)

    assert_equal [ version ], items(second).pluck("body_fingerprint")
    assert_equal [ @node_run.id ], items(second).pluck("reused_from")
  end

  test "a retry that comes while the child is still open and finds it completed at its start reuses it" do
    start([ { "id" => "a" } ])
    open_item_run
    second, second_node = retried_run
    third, third_node = retried_run(second)
    start([ { "id" => "a" } ], step_run: second_node, run: second)
    close(child(0), "completed")

    assert_equal %w[reused], states(start([ { "id" => "a" } ], step_run: third_node, run: third))
  end

  test "a retry more than ten runs back is refused, ten back is not" do
    runs = [ @run ]
    11.times { runs << retried_run(runs.last).first }
    tenth = runs[10].step_runs.find_by!(step_id: @node.id)
    deepest = runs[11].step_runs.find_by!(step_id: @node.id)

    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: tenth, run: runs[10]))
    result = start([ { "id" => "a" } ], step_run: deepest, run: runs[11])
    assert_equal "failed", result["outcome"]
    assert_equal "This run retries more than 10 runs back, so its finished items can't be found. Start a new run instead.", deepest.reload.error_message
    assert_empty deepest.child_runs
  end

  test "an item finished in any run of the chain is reused, not only in the nearest run that read its items" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    done = close(child(0), "completed")
    close(child(1), "failed")
    second, second_node = retried_run
    start([ { "id" => "b" } ], step_run: second_node, run: second)
    close(child(0, step_run: second_node), "failed")
    third, third_node = retried_run(second)

    result = start([ { "id" => "a" }, { "id" => "b" } ], step_run: third_node, run: third)

    assert_equal %w[reused to_start], states(result)
    assert_equal done.id, result.dig("items", 0, "child_run_id")
  end

  test "an item still open in an older run of the chain is not started either" do
    start([ { "id" => "a" } ])
    open_item_run
    second, second_node = retried_run
    start([ { "id" => "b" } ], step_run: second_node, run: second)
    third, third_node = retried_run(second)

    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: third_node, run: third))
  end

  test "the same key with a changed value is refused while the earlier child is open" do
    start([ { "id" => "a", "n" => 1 } ])
    open_item_run
    second, second_node = retried_run

    assert_equal %w[refused], states(start([ { "id" => "a", "n" => 2 } ], step_run: second_node, run: second))
    assert_empty second_node.child_runs
  end

  test "the same key with a changed body version is refused while the earlier child is open, and runs once it failed" do
    start([ { "id" => "a" } ])
    open_item_run
    @write.update_columns(instructions: "Changed #{SecureRandom.hex(3)}")
    second, second_node = retried_run

    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
    close(child(0), "failed")
    third, third_node = retried_run(second)
    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: third_node, run: third))
  end

  test "without a key, an equal value under a changed body version is refused while the earlier child is open" do
    settings(item_key: nil)
    start([ { "n" => 1 } ])
    open_item_run
    @write.update_columns(instructions: "Changed #{SecureRandom.hex(3)}")
    second, second_node = retried_run

    assert_equal %w[refused], states(start([ { "n" => 1 } ], step_run: second_node, run: second))
  end

  test "a pending child whose parent step run has ended does not block its item" do
    start([ { "id" => "a" } ])
    child(0).update_columns(state: "pending")
    attempt = retry_attempt

    assert_equal %w[to_start], states(start(step_run: attempt))
  end

  test "under fail_fast an item refused because it is still open does not stop the items after it" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" } ])
    open_item_run(0)
    close(child(1), "failed")
    attempt = retry_attempt

    assert_equal %w[refused to_start], states(start(step_run: attempt))
    assert_equal [ nil, nil ], items(attempt).pluck("stop")
  end

  def file_list(run, text)
    source = create(:step, workflow: @parent, name: "Source #{run.id}", position: 60 + (run.id % 1000), output_asset_specs: [ { "name" => "list.json" } ])
    source_run = create(:step_run, workflow_run: run, step: source, state: "completed")
    run.workflow_run_assets.create!(name: "list.json", produced_by_step_run: source_run, content_type: "application/json", file_size: text.bytesize,
                                    s3_key: "workflow_runs/#{run.id}/steps/#{source_run.id}/list.json", file: StringIO.new(text))
    @node.update_columns(kind_config: node_config(items: { "output" => { "step" => source.id, "file" => "list.json" } }))
  end

  test "a whole number written in exponent form above 2^53 is the same item as the integer the database keeps" do
    start([ { "id" => "a", "amount" => 1 } ])
    close(child(0), "completed")
    kept = items
    kept[0]["value"] = { "id" => "a", "amount" => 99_999_999_999_999_990_000_000 }
    @node_run.update_columns(loop_items: kept)
    second, second_node = retried_run
    file_list(second, %([{"id":"a","amount":1e23}]))

    assert_equal %w[reused], states(enabled { ChildRuns.start(second_node.reload) })
  end

  test "a cosmetic save of the body does not make a retry run the item again, a change of behaviour does" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    @body.update_columns(name: "Renamed", description: "New words", budget_cents: 500)
    @write.update_columns(name: "Renamed step", canvas_position: { "x" => 10, "y" => 20 }, position: 9)
    second, second_node = retried_run
    assert_equal %w[reused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))

    @write.update_columns(instructions: "Write it differently")
    third, third_node = retried_run(second)
    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: third_node, run: third))
  end

  test "a new version number of the body with the same behaviour is not a change" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    @body.update_columns(current_version_number: @body.reload.current_version_number + 5)
    second, second_node = retried_run

    assert_equal %w[reused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  test "the body a child runs is recorded when the child is created, not read again later" do
    before = Workflows::BodyFingerprint.of(@body.reload)
    start([ { "id" => "a" } ])
    @write.update_columns(instructions: "Edited after the child was created")
    close(child(0), "completed")

    assert_equal before, items.first["body_fingerprint"]
    assert_not_equal before, Workflows::BodyFingerprint.of(@body.reload)
    second, second_node = retried_run
    assert_equal %w[to_start], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  test "a pending child whose step run waits for input still blocks its item" do
    start([ { "id" => "a" } ])
    child(0).update_columns(state: "pending")
    @node_run.update_columns(state: "waiting_input")
    second, second_node = retried_run

    assert_equal %w[refused], states(start([ { "id" => "a" } ], step_run: second_node, run: second))
  end

  test "a stop after a budget stop does not turn the budget marker into a fail_fast one" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "completed")
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)
    enabled { ChildRuns.closed(@node_run.reload, child(0).id) }
    ChildRuns.cancel_running(@node_run.reload, "stopped")
    enabled { ChildRuns.closed(@node_run.reload, child(1).id) }

    assert_equal [ nil, "budget", "budget" ], items.pluck("stop")
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal [ "2 of 3 items failed.", "budget_exceeded" ], @node_run.reload.values_at(:error_message, :error_category)
  end

  test "a failed item does not add a fail_fast marker to a loop whose start was already stopped by the budget" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    WorkflowRun.where(parent_step_run_id: @node_run.id, item_index: [ 1, 2 ]).delete_all
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)
    start
    close(child(0), "failed")

    enabled { ChildRuns.closed(@node_run.reload, child(0).id) }

    assert_equal [ nil, "budget", "budget" ], items.pluck("stop")
    ChildRuns.finish(@node_run.reload)
    assert_equal "budget_exceeded", @node_run.reload.error_category
  end

  test "a stop with nothing running leaves no queued child pending" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "failed")

    assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
    assert_equal %w[failed cancelled cancelled], @node_run.child_runs.order(:item_index).pluck(:state)
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal %w[failed not_started not_started], items_json.pluck("status")
  end

  test "without a key, a changed item is refused while any child of the earlier run is still open, then runs" do
    settings(item_key: nil)
    start([ { "n" => 1 } ])
    open_item_run
    second, second_node = retried_run
    assert_equal %w[refused], states(start([ { "n" => 2 } ], step_run: second_node, run: second))
    assert_empty second_node.child_runs

    close(child(0), "failed")
    third, third_node = retried_run(second)
    assert_equal %w[to_start], states(start([ { "n" => 2 } ], step_run: third_node, run: third))
  end

  test "the body a child runs is recorded when the child starts, so an edit during the loop is seen by the items after it" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    first = items.first["body_fingerprint"]
    @write.update_columns(instructions: "Edited while the loop ran")
    child(1).start!

    assert_equal first, items.first["body_fingerprint"]
    assert_equal Workflows::BodyFingerprint.of(@body.reload), items.second["body_fingerprint"]
    assert_not_equal first, items.second["body_fingerprint"]
  end

  test "a child whose item can't be stamped still starts" do
    start([ { "id" => "a" } ])
    @node_run.update_columns(loop_items: [ 5 ])

    assert_nothing_raised { child(0).start! }
    assert_equal "running", child(0).state
  end

  test "a child that starts leaves an entry that is not its own, or that is a kept run, as it is" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    stored = items.pluck("body_fingerprint")
    @write.update_columns(instructions: "Edited later")
    marked = items
    marked[0]["run_id"] = nil
    marked[1]["reused_from"] = @node_run.id
    @node_run.update_columns(loop_items: marked)

    child(0).start!
    child(1).start!

    assert_equal stored, items.pluck("body_fingerprint")
  end

  test "the name of a step with no instructions is part of what the body does, a sub-step name too" do
    @write.update_columns(instructions: "")
    before = Workflows::BodyFingerprint.of(@body.reload)
    @write.update_columns(name: "Another name")
    assert_not_equal before, Workflows::BodyFingerprint.of(@body.reload)

    @write.update_columns(name: "Write", instructions: "Say it")
    named = Workflows::BodyFingerprint.of(@body.reload)
    @write.update_columns(name: "Renamed again")
    assert_equal named, Workflows::BodyFingerprint.of(@body.reload)

    @write.sub_steps.create!(name: "One", instructions: "x", position: 1)
    sub = Workflows::BodyFingerprint.of(@body.reload)
    @write.sub_steps.first.update_columns(name: "Two")
    assert_not_equal sub, Workflows::BodyFingerprint.of(@body.reload)
  end

  test "negative zero is the same item as the zero the database keeps" do
    start([ { "id" => "a", "x" => 0 } ])
    close(child(0), "completed")
    second, second_node = retried_run
    file_list(second, %([{"id":"a","x":-0.0}]))

    assert_equal %w[reused], states(enabled { ChildRuns.start(second_node.reload) })
  end

  test "a fail_fast stop after a budget stop still marks the queued rows and answers stop again when redelivered" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    WorkflowRun.where(parent_step_run_id: @node_run.id, item_index: 2).delete_all
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)
    start
    close(child(0), "failed")

    assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
    assert_equal [ nil, true, true ], items.map { |entry| entry["not_started"] }
    assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
  end

  test "a redelivered closed after a fail_fast stop with children still running answers stop again" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "failed")
    child(1).update_columns(state: "running")

    assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
    assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
    assert enabled { ChildRuns.closed(@node_run.reload, child(1).id) }["stop"]
  end

  test "an item blocked only because another item's run is still open says so" do
    settings(item_key: nil)
    start([ { "n" => 1 } ])
    open_item_run
    second, second_node = retried_run
    start([ { "n" => 2 } ], step_run: second_node, run: second)

    assert_equal "Item 1 was not started because an earlier item is still running.", items(second_node).first["error"]
  end

  test "an empty object and an empty list are different values" do
    start([ { "id" => "a", "x" => {} } ])
    close(child(0), "completed")
    second, second_node = retried_run

    assert_equal %w[to_start], states(start([ { "id" => "a", "x" => [] } ], step_run: second_node, run: second))
  end

  test "a re-delivered start of a retry reuses the rows it created" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    attempt = retry_attempt
    first = start(step_run: attempt)

    assert_no_difference("WorkflowRun.count") { assert_equal %w[reused to_start], states(start(step_run: attempt)) }
    assert_equal first["items"].pluck("child_run_id"), start(step_run: attempt)["items"].pluck("child_run_id")
  end

  test "fail_fast stops the loop when a closed child did not complete" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "completed")

    assert_equal({ "stop" => false, "cancelled" => false }, enabled { ChildRuns.closed(@node_run.reload, child(0).id) })

    close(child(1), "failed")

    assert_equal({ "stop" => true, "cancelled" => false }, enabled { ChildRuns.closed(@node_run.reload, child(1).id) })
    assert_equal [ nil, "fail_fast", nil ], items.pluck("stop")
    assert_equal [ nil, nil, true ], items.pluck("not_started")
  end

  test "continue never stops on a failed item" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "failed")

    assert_equal({ "stop" => false, "cancelled" => false }, enabled { ChildRuns.closed(@node_run.reload, child(0).id) })
    assert_equal [ nil, nil ], items.pluck("stop")
  end

  test "fail_fast ends the node failed with the item that failed, and marks the rest not started" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    enabled { ChildRuns.closed(@node_run.reload, child(1).id) }
    ChildRuns.cancel_running(@node_run.reload, "stopped")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "Item 2 failed, so the rest were stopped.", @node_run.reload.error_message
    assert_nil @node_run.error_category
    assert_equal %w[completed failed not_started], items_json.pluck("status")
  end

  test "a stop that was already decided is answered the same when the activity is delivered again" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "failed")

    2.times { assert enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"] }
    assert_equal [ "fail_fast", nil ], items.pluck("stop")
  end

  test "fail_fast does not stop when nothing is left to stop, but the node still reports the item" do
    settings(on_item_failure: "fail_fast")
    start([ { "id" => "a" } ])
    close(child(0), "failed")

    refute enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "Item 1 failed.", @node_run.reload.error_message
  end

  test "fail_fast starts nothing after an item that is refused at start" do
    settings(on_item_failure: "fail_fast")
    result = start([ { "id" => "SECRET", "$x" => 1 }, { "id" => "b" } ])

    assert_equal %w[refused not_started], states(result)
    assert_equal 0, @node_run.child_runs.count
    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "Item 1 failed, so the rest were stopped.", @node_run.reload.error_message
    assert_not_includes items.pluck("error").to_json, "SECRET"
    assert_equal %w[failed not_started], items_json.pluck("status")
  end

  test "closed reports a cancelled run" do
    start([ { "id" => "a" } ])
    @run.update_columns(state: "cancelled")

    assert_equal({ "stop" => false, "cancelled" => true }, enabled { ChildRuns.closed(@node_run.reload, child(0).id) })
  end

  test "the root cap stops the loop before the next item and marks the node budget exceeded" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    close(child(0), "completed")
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)

    assert_equal({ "stop" => true, "cancelled" => false }, enabled { ChildRuns.closed(@node_run.reload, child(0).id) })
    assert_equal [ nil, "budget", "budget" ], items.pluck("stop")
    assert_equal [ nil, true, true ], items.pluck("not_started")
    assert_match(/\ABudget exceeded: /, items.second["error"])
    assert_equal "budget_exceeded", @run.reload.failure_reason
    ChildRuns.cancel_running(@node_run.reload, "stopped")

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal [ "failed", "budget_exceeded", "2 of 3 items failed." ], @node_run.reload.values_at(:state, :error_category, :error_message)
    assert_equal %w[completed not_started not_started], items_json.pluck("status")
  end

  test "the root cap does not stop a loop with nothing left to start" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)

    assert_equal({ "stop" => false, "cancelled" => false }, enabled { ChildRuns.closed(@node_run.reload, child(0).id) })
    assert_nil @run.reload.failure_reason
  end

  test "the root cap leaves a loop under it running" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    @run.update_columns(budget_cents: 100)
    spend(@run, 40)

    refute enabled { ChildRuns.closed(@node_run.reload, child(0).id) }["stop"]
  end

  test "a budget stop is read from the marker, not from the wording of the message" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    @run.update_columns(budget_cents: 100)
    spend(@run, 100)
    enabled { ChildRuns.closed(@node_run.reload, child(0).id) }
    marked = items
    marked[1]["error"] = "Stopped."
    @node_run.update_columns(loop_items: marked)

    ChildRuns.finish(@node_run.reload)

    assert_equal "budget_exceeded", @node_run.reload.error_category
  end

  test "an item that failed without a marker is not a budget stop even when its text starts like one" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "failed")
    close(child(1), "completed")
    marked = items
    marked[0]["error"] = "Budget exceeded: made up"
    @node_run.update_columns(loop_items: marked)

    ChildRuns.finish(@node_run.reload)

    assert_nil @node_run.reload.error_category
  end

  test "an empty list completes the node with an empty items.json and an empty list per collected output" do
    result = start([])

    assert_equal({ "outcome" => nil, "max_parallel" => 2, "items" => [] }, result)
    assert_equal({ "outcome" => "completed" }, ChildRuns.finish(@node_run.reload))
    assert_equal [], items_json
    assert_equal [ "reports/items.json", "reports/report.md.json" ], @run.workflow_run_assets.order(:name).pluck(:name)
    assert_equal [], JSON.parse(@run.workflow_run_assets.find_by!(name: "reports/report.md.json").file.read)
    assert_equal @node.reload.output_asset_specs.pluck("name").sort, @run.workflow_run_assets.pluck(:name).sort
  end

  test "finishing twice writes each output once" do
    start([ { "id" => "a" } ])
    close(child(0), "completed")
    @node_run.update_columns(state: "running")

    ChildRuns.finish(@node_run.reload)
    @node_run.update_columns(state: "running")

    assert_no_difference("WorkflowRunAsset.count") { ChildRuns.finish(@node_run.reload) }
  end

  test "a cancelled stop writes no collected output" do
    start([ { "id" => "a" } ])

    ChildRuns.finish(@node_run.reload, stopped: "cancelled")

    assert_equal 0, @run.workflow_run_assets.count
  end

  test "an item the loop refused is a failed item in items.json and its text is not echoed" do
    start([ { "id" => "SECRET-ITEM", "$x" => 1 }, { "id" => "b" } ])
    close(child(1), "completed")

    ChildRuns.finish(@node_run.reload)

    rows = items_json
    assert_equal %w[failed completed], rows.pluck("status")
    assert_equal [ nil, child(1).id ], rows.pluck("run_id")
    assert_not_includes rows.first.keys, "error"
  end

  test "items.json carries no failure reason, run input or error text" do
    @run.update_columns(shared_context: @run.shared_context.merge("token" => "SECRET-CONTEXT"))
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    child(1).update_columns(failure_reason: "SECRET-REASON")
    child(1).step_runs.first.update_columns(error_message: "SECRET-STEP-ERROR")

    ChildRuns.finish(@node_run.reload)

    written = @run.workflow_run_assets.map { |asset| asset.file.read }.join
    %w[SECRET-REASON SECRET-STEP-ERROR SECRET-CONTEXT].each { |marker| assert_not_includes written, marker }
  end

  test "a For each can repeat over the items.json of another" do
    second = enabled do
      create(:step, workflow: @parent, name: "Then each", position: 2, kind: "run_workflow", agent: nil, depends_on_step_ids: [ @node.id ],
                    kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "output" => { "step" => @node.id, "file" => "reports/items.json" } } } })
    end
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
    start([ { "id" => "a" }, { "id" => "b" } ])
    close(child(0), "completed")
    close(child(1), "failed")
    ChildRuns.finish(@node_run.reload)
    @node_run.update_columns(state: "completed")
    second_run = @run.step_runs.find_by!(step_id: second.id)

    result = enabled { ChildRuns.start(second_run) }

    assert_equal %w[to_start to_start], states(result)
    assert_equal %w[completed failed], second_run.reload.loop_items.map { |entry| entry.dig("value", "status") }
    assert_equal %w[0 1], second_run.loop_items.pluck("key")
  end

  test "a collected output over 10 MB fails the node and writes no file" do
    names = 20.times.map { |i| "out#{i}.md" }
    wide = create(:step, workflow: @body, name: "Wide", position: 2, output_asset_specs: names.map { |name| { "name" => name } })
    @node.update_columns(kind_config: node_config.merge("collect" => names.map { |name| { "step_key" => wide.id.to_s, "output_name" => name } }))
    @node_run.update_columns(state: "pending")
    @run.update_columns(state: "running")
    start(22.times.map { |i| { "id" => i.to_s } })
    # Control characters take six bytes each in JSON, so 4 KB of them inlines as 24 KB.
    text = "\u0001" * 4096
    22.times do |index|
      run = child(index)
      step_run = run.step_runs.find_by!(step_id: wide.id)
      step_run.update_columns(state: "completed")
      names.each do |name|
        run.workflow_run_assets.create!(name: name, produced_by_step_run: step_run, content_type: "text/markdown", file_size: text.bytesize,
                                        s3_key: "workflow_runs/#{run.id}/steps/#{step_run.id}/#{name}", file: StringIO.new(text))
      end
      run.update_columns(state: "completed")
    end

    assert_equal({ "outcome" => "failed" }, ChildRuns.finish(@node_run.reload))
    assert_equal "The collected output is larger than 10 MB.", @node_run.reload.error_message
    assert_equal 0, @run.workflow_run_assets.count
  end
end
