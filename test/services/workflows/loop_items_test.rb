# frozen_string_literal: true

require "test_helper"

class Workflows::LoopItemsTest < ActiveSupport::TestCase
  LoopItems = Workflows::LoopItems
  ChildRuns = Workflows::ChildRuns

  test "an item's status is told once for the run page and the collected outputs" do
    entry = { "index" => 0 }
    run = ->(state) { WorkflowRun.new(state: state) }
    table = [
      [ entry, nil, "failed" ], [ entry.merge("not_started" => true), nil, "not_started" ], [ entry.merge("stop" => "budget"), nil, "not_started" ],
      [ entry, run.call("completed"), "completed" ], [ entry, run.call("pending"), "not_started" ],
      [ entry.merge("not_started" => true), run.call("running"), "not_started" ], [ entry, run.call("failed"), "failed" ],
      [ entry, run.call("cancelled"), "cancelled" ], [ entry, run.call("running"), "running" ]
    ]

    table.each do |item, item_run, expected|
      assert_equal expected, LoopItems.status(item, item_run), "#{item} with #{item_run&.state.inspect}"
      assert_equal expected, Workflows::LoopSummary.status(item, item_run) unless expected == "running"
    end
  end

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @parent = create(:workflow, scope: @project, name: "Parent")
    @node = enabled do
      create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                    kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "context" => "input.list" }, "item_key" => "id" } })
    end
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    assert @run.persisted?, @run.errors.full_messages.to_sentence
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def write_list(list) = @run.update_columns(shared_context: @run.shared_context.merge("input" => { "list" => list }))

  def settings(**changes)
    @node.update_columns(kind_config: @node.kind_config.merge("for_each" => @node.kind_config["for_each"].merge(changes.stringify_keys)))
  end

  def snapshot(list, **changes)
    write_list(list)
    settings(**changes) if changes.any?
    LoopItems.snapshot!(@node_run.reload)
  end

  def refusal(list, **changes) = assert_raises(LoopItems::Refused) { snapshot(list, **changes) }.message

  def write_file(text, name: "list.json")
    source = create(:step, workflow: @parent, name: "Source #{name}", position: 100 + Step.count, output_asset_specs: [ { "name" => name } ])
    step_run = create(:step_run, workflow_run: @run, step: source, state: "completed")
    @run.workflow_run_assets.create!(name: name, produced_by_step_run: step_run, content_type: "application/json", file_size: text.bytesize,
                                     s3_key: "workflow_runs/#{@run.id}/steps/#{step_run.id}/#{name}", file: StringIO.new(text))
    settings(items: { "output" => { "step" => source.id, "file" => name } })
    source
  end

  test "over the cap fails before any child" do
    write_list(26.times.map { |i| { "id" => i } })

    assert_no_difference("WorkflowRun.count") { assert_equal "failed", enabled { ChildRuns.start(@node_run) }["outcome"] }
    assert_equal "The list has 26 items, more than this For each's limit of 25. Nothing was started.", @node_run.reload.error_message
    assert_nil @node_run.loop_items
  end

  test "a list at the cap starts every item, none truncated" do
    write_list(25.times.map { |i| { "id" => i } })

    assert_equal 25, enabled { ChildRuns.start(@node_run) }["items"].size
  end

  test "hostile lists are refused without echoing them" do
    {
      { "not" => "a list" } => "The list to repeat over isn't a JSON array.",
      "SECRET-TEXT" => "The list to repeat over isn't a JSON array.",
      [ { "id" => "x" * 4_100 } ] => "Item 1 is larger than 4 KB.",
      [ { "id" => "a" }, { "id" => "b" }, { "id" => "a" } ] => "Items 1 and 3 have the same key; keys must be unique.",
      101.times.map { |i| { "id" => i } } => "The list has 101 items, more than this For each's limit of 100. Nothing was started."
    }.each do |list, message|
      assert_equal message, refusal(list, max_items: 100)
    end
    assert_equal "The list is larger than 1 MB.", refusal(Array.new(2000) { |i| { "id" => i, "pad" => "y" * 600 } }, max_items: 100)
  end

  test "an item over 4 KB is refused by its position, never its value" do
    message = refusal([ { "id" => "a" }, { "id" => "SECRET-MARKER" * 400 } ])

    assert_equal "Item 2 is larger than 4 KB.", message
    assert_not_includes message, "SECRET-MARKER"
  end

  test "a file bigger than 1 MB is refused, whatever the size it declares" do
    write_file([ { "id" => 1, "pad" => "z" * 1_100_000 } ].to_json)

    assert_equal "The list is larger than 1 MB.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
    WorkflowRunAsset.where(workflow_run: @run).update_all(file_size: 10)
    assert_equal "The list is larger than 1 MB.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
  end

  test "the snapshot is stable across retries" do
    snapshot([ { "id" => "a" } ])
    write_list([ { "id" => "b" } ])

    assert_equal [ "a" ], LoopItems.snapshot!(@node_run.reload).pluck("key")
    assert_equal [ "a" ], LoopItems.snapshot!(StepRun.find(@node_run.id)).pluck("key")
  end

  test "an item's shape: index, key, value and the fields a retry fills in" do
    items = snapshot([ { "id" => "a", "n" => 1 }, { "id" => 7 } ])

    assert_equal [ { "index" => 0, "key" => "a", "value" => { "id" => "a", "n" => 1 }, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil },
                   { "index" => 1, "key" => "7", "value" => { "id" => 7 }, "run_id" => nil, "reused_from" => nil, "body_fingerprint" => nil, "error" => nil } ], items
    assert_equal items, @node_run.reload.loop_items
  end

  test "without item_key the key is the index" do
    @node.update_columns(kind_config: @node.kind_config.merge("for_each" => { "items" => { "context" => "input.list" } }))

    assert_equal %w[0 1], snapshot([ { "x" => 1 }, { "x" => 1 } ]).pluck("key")
  end

  test "a key that is not text or a number is refused" do
    [ [ { "id" => nil } ], [ { "id" => [ 1 ] } ], [ { "id" => "" } ], [ { "other" => 1 } ], [ { "id" => true } ] ].each do |list|
      assert_equal "The key of item 1 isn't text or a number.", refusal(list), list.inspect
    end
  end

  test "the list can be a .json file of an earlier step" do
    write_file([ { "id" => "a" }, { "id" => "b" } ].to_json)

    assert_equal %w[a b], LoopItems.snapshot!(@node_run.reload).pluck("key")
  end

  test "a file that is missing or not an array is refused" do
    @node.update_columns(kind_config: @node.kind_config.merge("for_each" => { "items" => { "output" => { "step" => @node.id, "file" => "list.json" } } }))
    assert_equal "The list to repeat over is not available: the step hasn't completed in this run.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message

    write_file("not json {")
    assert_equal "The list to repeat over isn't a JSON array.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
    write_file({ "id" => 1 }.to_json, name: "obj.json")
    assert_equal "The list to repeat over isn't a JSON array.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
  end

  test "an item's placeholders stay text" do
    snapshot([ { "id" => "1", "name" => "{{context:secrets.token}}" } ])
    enabled { ChildRuns.start(@node_run.reload) }

    child = @node_run.child_runs.sole
    assert_equal "{{context:secrets.token}}", child.shared_context.dig("input", "item", "name")
    assert_equal({ "id" => "1", "name" => "{{context:secrets.token}}" }, @node_run.reload.loop_items.first["value"])
  end

  test "a context path through a text or a number refuses the list, it does not raise" do
    [ { "list" => "text" }, { "list" => 5 }, { "list" => { "a" => "text" }, "deep" => 1 } ].each do |input|
      @run.update_columns(shared_context: @run.shared_context.merge("input" => input))
      @node.update_columns(kind_config: @node.kind_config.merge("for_each" => { "items" => { "context" => "input.list.rows" } }))

      assert_equal "The list to repeat over isn't a JSON array.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
    end
  end

  test "a file list with a repeated key is not a list" do
    write_file('[ { "id": "a", "id": "b" } ]')

    assert_equal "The list to repeat over isn't a JSON array.", assert_raises(LoopItems::Refused) { LoopItems.snapshot!(@node_run.reload) }.message
  end

  test "a key longer than 200 characters is refused, 200 is kept" do
    assert_equal "The key of item 1 is longer than 200 characters.", refusal([ { "id" => "k" * 201 } ])
    assert_equal [ "k" * 200 ], snapshot([ { "id" => "k" * 200 } ]).pluck("key")
  end

  test "an empty list starts nothing and finish completes the node" do
    write_list([])

    result = enabled { ChildRuns.start(@node_run) }

    assert_equal({ "outcome" => nil, "max_parallel" => 3, "items" => [] }, result)
    assert_equal [], @node_run.reload.loop_items
    assert_equal({ "outcome" => "completed" }, ChildRuns.finish(@node_run))
    assert_predicate @node_run.reload, :completed?
  end
end
