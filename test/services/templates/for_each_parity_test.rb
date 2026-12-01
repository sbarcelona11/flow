# frozen_string_literal: true

require "test_helper"

# P16/P13b lesson: the template validator is exactly as strict as the model. The same For each settings are given to a Step and
# to a package that carries them by step key; both accept or both refuse.
class Templates::ForEachParityTest < ActiveSupport::TestCase
  ITEM = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ].freeze

  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @body = create(:workflow, scope: @project, name: "Body", config: { "inputs" => ITEM })
    @parent = create(:workflow, scope: @project, name: "Parent")
    @source = create(:step, workflow: @parent, name: "Src", position: 1, output_asset_specs: [ { "name" => "list.json" } ])
  end

  def items(ref, file: "list.json") = { "output" => { "step" => ref, "file" => file } }

  def model_accepts?(settings, inputs: nil)
    config = { "workflow_id" => @body.id, "for_each" => settings }
    config["inputs"] = inputs if inputs
    step = Step.new(workflow: @parent, name: "Each", kind: "run_workflow", kind_config: config, depends_on_step_ids: [ @source.id ])
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company) { step.valid? } }
  end

  def package_accepts?(settings, inputs: nil, body_inputs: ITEM)
    config = { "workflow" => "body", "for_each" => settings }
    config["inputs"] = inputs if inputs
    definition = {
      "format_version" => 2, "namespace" => "acme", "slug" => "parity", "version" => 1, "name" => "Parity",
      "workflows" => [
        { "key" => "parent", "name" => "Parent", "run_inputs" => [ { "name" => "list", "label" => "List", "type" => "aixle/string@1", "required" => true } ],
          "steps" => [ { "key" => "src", "name" => "Src", "kind" => "agent", "instructions" => "x", "output_asset_specs" => [ { "name" => "list.json" } ] },
                       { "key" => "each", "name" => "Each", "kind" => "run_workflow", "depends_on" => [ "src" ], "kind_config" => config } ] },
        { "key" => "body", "name" => "Body", "run_inputs" => body_inputs, "steps" => [ { "key" => "w", "name" => "W", "kind" => "agent", "instructions" => "x" } ] }
      ]
    }
    Templates::Validator.new(Templates::Package.new(definition: definition), public_catalog: false).errors.empty?
  end

  def assert_same_verdict(label, expected, settings = nil, inputs: nil, &build)
    model = build ? build.call(@source.id) : settings
    package = build ? build.call("src") : settings
    assert_equal expected, model_accepts?(model, inputs: inputs), "model: #{label}"
    assert_equal expected, package_accepts?(package, inputs: inputs), "package: #{label}"
  end

  test "the same settings are accepted or refused by both" do
    {
      "defaults" => [ true, ->(ref) { { "items" => items(ref) } } ],
      "context list" => [ true, ->(_) { { "items" => { "context" => "input.list" } } } ],
      "all settings" => [ true, ->(ref) { { "items" => items(ref), "item_key" => "id", "max_items" => 100, "max_parallel" => 10, "on_item_failure" => "fail_fast" } } ],
      "smallest settings" => [ true, ->(ref) { { "items" => items(ref), "max_items" => 1, "max_parallel" => 1 } } ],
      "max_items 0" => [ false, ->(ref) { { "items" => items(ref), "max_items" => 0 } } ],
      "max_items 101" => [ false, ->(ref) { { "items" => items(ref), "max_items" => 101 } } ],
      "max_items text" => [ false, ->(ref) { { "items" => items(ref), "max_items" => "5" } } ],
      "max_parallel 0" => [ false, ->(ref) { { "items" => items(ref), "max_parallel" => 0 } } ],
      "max_parallel 11" => [ false, ->(ref) { { "items" => items(ref), "max_parallel" => 11 } } ],
      "on_item_failure" => [ false, ->(ref) { { "items" => items(ref), "on_item_failure" => "ignore" } } ],
      "item_key expression" => [ false, ->(ref) { { "items" => items(ref), "item_key" => "a[" } } ],
      "item_key blank" => [ false, ->(ref) { { "items" => items(ref), "item_key" => "" } } ],
      "item_key number" => [ false, ->(ref) { { "items" => items(ref), "item_key" => 1 } } ],
      "item_key too long" => [ false, ->(ref) { { "items" => items(ref), "item_key" => "x" * 257 } } ],
      "typed text" => [ false, ->(_) { { "items" => { "literal" => "a" } } } ],
      "not a .json file" => [ false, ->(ref) { { "items" => items(ref, file: "list.txt") } } ],
      "creates_dependency" => [ false, ->(ref) { { "items" => items(ref).merge("creates_dependency" => true) } } ],
      "unknown setting" => [ false, ->(ref) { { "items" => items(ref), "extra" => 1 } } ],
      "no list" => [ false, ->(_) { {} } ],
      "not an object" => [ false, ->(_) { "yes" } ]
    }.each { |label, (expected, build)| assert_same_verdict(label, expected, &build) }
  end

  test "both refuse an input named item and a body without it" do
    assert_same_verdict("item set by hand", false, { "items" => { "context" => "input.list" } }, inputs: { "item" => { "literal" => "x" } })
    row = [ { "name" => "row", "label" => "Row", "type" => "aixle/record@1", "required" => true } ]
    @body.update_columns(config: { "inputs" => row })

    assert_not model_accepts?({ "items" => { "context" => "input.list" } })
    assert_not package_accepts?({ "items" => { "context" => "input.list" } }, body_inputs: row)
    text = [ { "name" => "item", "label" => "Item", "type" => "aixle/string@1", "required" => true } ]
    @body.update_columns(config: { "inputs" => text })

    assert_not model_accepts?({ "items" => { "context" => "input.list" } })
    assert_not package_accepts?({ "items" => { "context" => "input.list" } }, body_inputs: text)
  end
end
