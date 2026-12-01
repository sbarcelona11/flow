# frozen_string_literal: true

require "test_helper"

class Workflows::CollectedOutputTest < ActiveSupport::TestCase
  CollectedOutput = Workflows::CollectedOutput
  ChildRuns = Workflows::ChildRuns

  OUTPUTS = %w[note.md data.json big.md pic.png].freeze

  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    create(:agent_credential, user: @user, company: @company)
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: OUTPUTS.map { |name| { "name" => name } })
    @parent = create(:workflow, scope: @project, name: "Parent")
    collect = OUTPUTS.map { |name| { "step_key" => @write.id.to_s, "output_name" => name } }
    @node = enabled do
      create(:step, workflow: @parent, name: "Each", position: 1, kind: "run_workflow", agent: nil,
                    kind_config: { "workflow_id" => @body.id, "output_name" => "out", "collect" => collect,
                                   "for_each" => { "items" => { "context" => "input.list" }, "item_key" => "id" } })
    end
    @run = WorkflowService.enqueue(workflow: @parent, project: @project, user: @user, source: :web)
    @node_run = @run.step_runs.find_by!(step_id: @node.id)
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def start(list)
    @run.update_columns(shared_context: @run.shared_context.merge("input" => { "list" => list }))
    enabled { ChildRuns.start(@node_run.reload) }
  end

  def child(index) = @node_run.child_runs.find_by!(item_index: index)

  def finish_child(index, state, files = {})
    child = child(index)
    write_run = child.step_runs.find_by!(step_id: @write.id)
    write_run.update_columns(state: "completed")
    files.each do |name, (content, type)|
      child.workflow_run_assets.create!(name: name, produced_by_step_run: write_run, content_type: type, file_size: content.bytesize,
                                        s3_key: "workflow_runs/#{child.id}/steps/#{write_run.id}/#{name}", file: StringIO.new(content))
    end
    child.update_columns(state: state)
    child
  end

  def small(index) = { "note.md" => [ "Note #{index}", "text/markdown" ], "data.json" => [ %({"score":#{index}}), "application/json" ] }

  def written(name) = JSON.parse(@run.workflow_run_assets.find_by!(name: name, produced_by_step_run_id: @node_run.id).file.read)

  def items_asset = @run.workflow_run_assets.find_by!(name: "out/items.json", produced_by_step_run_id: @node_run.id)

  test "items.json lists every item in index order with its status, key, value and run" do
    start([ { "id" => "a", "n" => 1 }, { "id" => "b" }, { "id" => "c" } ])
    finish_child(0, "completed", small(0))
    finish_child(1, "failed")
    finish_child(2, "cancelled")

    CollectedOutput.items!(@node_run.reload)

    rows = written("out/items.json")
    assert_equal [ 0, 1, 2 ], rows.pluck("index")
    assert_equal %w[a b c], rows.pluck("key")
    assert_equal [ { "id" => "a", "n" => 1 }, { "id" => "b" }, { "id" => "c" } ], rows.pluck("item")
    assert_equal %w[completed failed cancelled], rows.pluck("status")
    assert_equal [ child(0).id, child(1).id, child(2).id ], rows.pluck("run_id")
    assert_equal [ %w[index key item status run_id outputs] ] * 3, rows.map(&:keys)
  end

  test "small text and JSON are inlined, a larger one or a binary one is referenced" do
    start([ { "id" => "a" } ])
    big = "x" * 5_000
    finish_child(0, "completed", small(0).merge("big.md" => [ big, "text/markdown" ], "pic.png" => [ "plain bytes", "image/png" ]))

    CollectedOutput.items!(@node_run.reload)

    outputs = written("out/items.json").first["outputs"]
    assert_equal "Note 0", outputs["note.md"]
    assert_equal({ "score" => 0 }, outputs["data.json"])
    %w[big.md pic.png].each do |name|
      asset = child(0).workflow_run_assets.find_by!(name: name)
      assert_equal({ "asset_id" => asset.id, "name" => name, "run_id" => child(0).id }, outputs[name])
    end
  end

  test "text at exactly 4 KB is inlined and one byte more is referenced" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    finish_child(0, "completed", "note.md" => [ "x" * 4096, "text/markdown" ])
    finish_child(1, "completed", "note.md" => [ "x" * 4097, "text/markdown" ])

    CollectedOutput.items!(@node_run.reload)

    first, second = written("out/items.json").map { |row| row.dig("outputs", "note.md") }
    assert_equal "x" * 4096, first
    assert_equal %w[asset_id name run_id], second.keys.sort
  end

  test "JSON that does not parse is inlined as the text it is" do
    start([ { "id" => "a" } ])
    finish_child(0, "completed", "data.json" => [ "not json", "application/json" ])

    CollectedOutput.items!(@node_run.reload)

    assert_equal "not json", written("out/items.json").first.dig("outputs", "data.json")
  end

  test "a collected list holds only the completed items' values in index order" do
    start([ { "id" => "a" }, { "id" => "b" }, { "id" => "c" } ])
    finish_child(0, "completed", small(0))
    finish_child(1, "failed", small(1))
    finish_child(2, "completed", small(2))

    CollectedOutput.items!(@node_run.reload)

    assert_equal [ "Note 0", "Note 2" ], written("out/note.md.json")
    assert_equal [ { "score" => 0 }, { "score" => 2 } ], written("out/data.json.json")
    assert_equal [], written("out/big.md.json")
  end

  test "the assets are exactly the names the step declares" do
    start([ { "id" => "a" } ])
    finish_child(0, "completed", small(0))

    CollectedOutput.items!(@node_run.reload)

    assert_equal @node.reload.output_asset_specs.pluck("name").sort, @run.workflow_run_assets.pluck(:name).sort
  end

  test "writing again keeps the first files" do
    start([ { "id" => "a" } ])
    finish_child(0, "completed", small(0))
    CollectedOutput.items!(@node_run.reload)
    ids = @run.workflow_run_assets.order(:id).pluck(:id)

    assert_no_difference("WorkflowRunAsset.count") { CollectedOutput.items!(@node_run.reload) }
    assert_equal ids, @run.workflow_run_assets.order(:id).pluck(:id)
  end

  test "an item that completed but lacks an output has no entry for it" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    finish_child(0, "completed", small(0))
    finish_child(1, "completed", "data.json" => [ "{}", "application/json" ])

    CollectedOutput.items!(@node_run.reload)

    assert_equal [ %w[note.md data.json], %w[data.json] ], written("out/items.json").map { |row| row["outputs"].keys }
    assert_equal [ "Note 0" ], written("out/note.md.json")
  end

  test "output over the cap fails and writes nothing" do
    start([ { "id" => "a" }, { "id" => "b" } ])
    finish_child(0, "completed", small(0))
    finish_child(1, "completed", small(1))

    error = assert_raises(CollectedOutput::TooLarge) { CollectedOutput.items!(@node_run.reload, max_bytes: 100) }

    assert_equal "The collected output is larger than 100 Bytes.", error.message
    assert_equal 0, @run.workflow_run_assets.count
  end

  test "output exactly at the cap is written" do
    start([ { "id" => "a" } ])
    finish_child(0, "completed", small(0))
    CollectedOutput.items!(@node_run.reload)
    size = items_asset.file_size
    @run.workflow_run_assets.destroy_all

    assert_nothing_raised { CollectedOutput.items!(@node_run.reload, max_bytes: size) }
    assert_equal 1, @run.workflow_run_assets.where(name: "out/items.json").count
  end

  test "a hundred items stay inside the cap" do
    @node.update_columns(kind_config: @node.kind_config.merge("for_each" => @node.kind_config["for_each"].merge("max_items" => 100)))
    start(100.times.map { |i| { "id" => i.to_s, "pad" => "p" * 3_000 } })
    100.times { |i| finish_child(i, "completed", "note.md" => [ "n" * 4_000, "text/markdown" ]) }

    CollectedOutput.items!(@node_run.reload)

    assert_operator items_asset.file_size, :<, Step::ACTION_OUTPUT_MAX_BYTES
    assert_equal (0...100).to_a, written("out/items.json").pluck("index")
  end
end
