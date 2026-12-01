# frozen_string_literal: true

require "test_helper"

class StepForEachTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project, name: "Parent")
    @body = body_with(type: "aixle/record@1")
  end

  def body_with(type:, name: "item", required: true)
    inputs = [ { "name" => name, "label" => "Item", "type" => type, "required" => required } ]
    create(:workflow, scope: @project, name: "Per #{type.split('/').last} #{name} #{SecureRandom.hex(3)}", config: { "inputs" => inputs })
  end

  def loop_step(body: @body, inputs: nil, **settings)
    config = { "workflow_id" => body.id, "for_each" => { "items" => { "context" => "input.list" } }.merge(settings.stringify_keys) }
    config["inputs"] = inputs if inputs
    Step.new(workflow: @workflow, name: "Each", kind: "run_workflow", kind_config: config)
  end

  def messages(step)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company) { step.valid? } }
    step.errors[:kind_config]
  end

  test "a context list is accepted and the settings left out take their defaults" do
    step = loop_step
    assert_empty messages(step)

    assert_equal({ "items" => { "context" => "input.list" }, "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" }, step.kind_config["for_each"])
    assert_equal [ 100, 25, 10, 3 ], [ Step::FOR_EACH_MAX_ITEMS, Step::FOR_EACH_DEFAULT_ITEMS, Step::FOR_EACH_MAX_PARALLEL, Step::FOR_EACH_DEFAULT_PARALLEL ]
  end

  test "an output list must be a .json file of a step, and its step id is normalised" do
    source = create(:step, workflow: @workflow, name: "Source", position: 1, output_asset_specs: [ { "name" => "list.json" } ])
    step = loop_step(items: { "output" => { "step" => source.id.to_s, "file" => "list.json" } })

    assert_empty messages(step)
    assert_equal source.id, step.kind_config.dig("for_each", "items", "output", "step")
    assert_includes messages(loop_step(items: { "output" => { "step" => source.id, "file" => "list.txt" } })), "For each items must read a .json file"
  end

  test "a For each declares its item list and one list per collected output as its files" do
    step = loop_step(item_key: nil)
    step.kind_config.merge!("output_name" => "reports", "collect" => [ { "step_key" => "9", "output_name" => "report.md" }, { "step_key" => "9", "output_name" => "data" } ])
    messages(step)

    assert_equal %w[reports/items.json reports/report.md.json reports/data.json], step.output_asset_specs.pluck("name")
  end

  test "a For each without collected outputs still declares its item list under the default folder" do
    step = loop_step
    messages(step)

    assert_equal [ "run/items.json" ], step.output_asset_specs.pluck("name")
  end

  test "a single Run a workflow step still declares each collected output as it is" do
    step = Step.new(workflow: @workflow, name: "One", kind: "run_workflow",
                    kind_config: { "workflow_id" => @body.id, "output_name" => "one", "collect" => [ { "step_key" => "9", "output_name" => "report.md" } ] })
    messages(step)

    assert_equal [ "one/report.md" ], step.output_asset_specs.pluck("name")
  end

  test "a collected output can't be called items, its list would take the item list's name" do
    step = loop_step
    step.kind_config["collect"] = [ { "step_key" => "9", "output_name" => "items" } ]

    assert_includes messages(step).join, "collect can't name an output items"
  end

  test "max_items runs from 1 to 100 and max_parallel from 1 to 10" do
    { max_items: [ 0, 101, "5", 2.5 ], max_parallel: [ 0, 11, "2" ] }.each do |name, values|
      range = name == :max_items ? "1 to 100" : "1 to 10"
      values.each { |value| assert_includes messages(loop_step(name => value)), "For each #{name} must be a whole number from #{range}", "#{name}: #{value.inspect}" }
    end
    assert_empty messages(loop_step(max_items: 100, max_parallel: 10))
    assert_empty messages(loop_step(max_items: 1, max_parallel: 1))
  end

  test "on_item_failure is continue or fail_fast" do
    assert_includes messages(loop_step(on_item_failure: "ignore")), "For each on_item_failure must be one of: continue, fail_fast"
    assert_empty messages(loop_step(on_item_failure: "fail_fast"))
  end

  test "item_key is a short JMESPath" do
    assert_empty messages(loop_step(item_key: "id"))
    assert_includes messages(loop_step(item_key: "x" * 257)), "For each item_key must be at most 256 bytes"
    assert_includes messages(loop_step(item_key: "")), "For each item_key must be a JMESPath expression"
    assert_includes messages(loop_step(item_key: 7)), "For each item_key must be a JMESPath expression"
    assert(messages(loop_step(item_key: "a[")).any? { |message| message.start_with?("For each item_key: The expression can't be read") })
  end

  test "the list is one binding of a file or a context key, nothing else" do
    {
      "no list" => [ loop_step(items: nil), "For each needs the list to repeat over (items)" ],
      "typed text" => [ loop_step(items: { "literal" => "a" }), "For each items must read a .json file of an earlier step or a context key, not typed text" ],
      "creates_dependency" => [ loop_step(items: { "output" => { "step" => 1, "file" => "a.json" }, "creates_dependency" => true }), "For each items can't carry creates_dependency" ],
      "two sources" => [ loop_step(items: { "context" => "input.list", "output" => { "step" => 1, "file" => "a.json" } }), "For each items must have exactly one of literal, output, context" ],
      "bad context" => [ loop_step(items: { "context" => "Not A Key" }), "For each items context must be a context key such as period.week_start" ]
    }.each do |label, (step, message)|
      assert_includes messages(step), message, label
    end
  end

  test "for_each is an object with known settings" do
    assert_includes messages(Step.new(workflow: @workflow, name: "Each", kind: "run_workflow", kind_config: { "workflow_id" => @body.id, "for_each" => "yes" })), "For each must be an object"
    assert_includes messages(loop_step(unknown: 1)), "For each has no setting named unknown"
  end

  test "the body needs a run input named item that takes a record" do
    sentence = "The workflow you repeat needs a run input named item that takes a record."
    assert_includes messages(loop_step(body: body_with(type: "aixle/record@1", name: "row"))), sentence
    assert_includes messages(loop_step(body: body_with(type: "aixle/integer@1"))), sentence
    assert_includes messages(loop_step(body: create(:workflow, scope: @project, name: "No inputs"))), sentence
    assert_empty messages(loop_step(body: body_with(type: "aixle/record@1")))
    assert_includes messages(loop_step(body: body_with(type: "aixle/string@1"))), sentence
  end

  test "item is filled in by the loop: not required in inputs and not settable there" do
    assert_empty messages(loop_step(inputs: {}))
    assert_includes messages(loop_step(inputs: { "item" => { "literal" => "x" } })), "inputs: item is filled in for each item by the For each, so it can't be set here"
  end

  test "another input of the body still needs its value" do
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true },
               { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true } ]
    body = create(:workflow, scope: @project, name: "Two inputs", config: { "inputs" => inputs })

    assert_includes messages(loop_step(body: body, inputs: {})), "inputs: Two inputs needs a value for the run input region"
    assert_empty messages(loop_step(body: body, inputs: { "region" => { "literal" => "EU" } }))
  end

  test "a step without for_each still needs its required input item" do
    step = Step.new(workflow: @workflow, name: "Run", kind: "run_workflow", kind_config: { "workflow_id" => @body.id })

    assert_includes messages(step), "inputs: #{@body.name} needs a value for the run input item"
  end

  test "the list can't be read from a step that is not in this workflow" do
    foreign = create(:step, workflow: @body, name: "Foreign", position: 1, output_asset_specs: [ { "name" => "list.json" } ])
    step = loop_step(items: { "output" => { "step" => foreign.id, "file" => "list.json" } })
    step.position = 9
    step.save!(validate: false)

    assert_includes Workflows::RunWorkflowCheck.errors(step), "For each items read steps that are not in this workflow: #{foreign.id}"
  end
end
