# frozen_string_literal: true

require "test_helper"

class Actions::PortableTargetsTest < ActiveSupport::TestCase
  include CompositeHelper

  setup do
    build_composite_project
    @transform = create(:step, workflow: @workflow, name: "Shape", kind: "action", agent: nil,
                               kind_config: { "target" => "transform", "expression" => "@", "arguments" => {} })
  end

  test "the refusal names the target" do
    assert_equal "Transform data steps can't be put in a package or a block yet.", Actions::PortableTargets.refusal(@transform.kind_config)
    assert_equal "Read a URL steps can't be put in a package or a block yet.", Actions::PortableTargets.refusal("target" => "http_request")
    assert_equal "Condition steps can't be put in a package or a block yet.", Actions::PortableTargets.refusal("target" => "condition")
    assert_nil Actions::PortableTargets.refusal("target" => "rest_operation")
  end

  test "a step on a branch of a Condition is refused for a block, so its edge is never dropped" do
    @transform.update_columns(branch_dependencies: { "1" => "then" })
    assert_match(/runs on a branch of a Condition/, Actions::PortableTargets.branch_refusal(@transform))
    assert_nil Actions::PortableTargets.branch_refusal(create(:step, workflow: @workflow, name: "Plain", position: 7))
  end

  def export = Templates::Exporter.new(project: @project, namespace: "acme", slug: "exported", name: "Exported", include_board: false).call

  test "a package carries the data targets in format 2, and a block still refuses them" do
    definition = export.package.definition
    assert_equal 2, definition["format_version"]
    assert_equal "transform", definition.dig("workflows", 0, "steps", 0, "kind_config", "target")

    extractor = Modules::Composite::Extractor
    invalid = assert_raises(extractor::Invalid) { extractor.new(workflow: @workflow, step_ids: [ @transform.id ], label: "Shapes").manifest }
    assert_equal "Shape: Transform data steps can't be put in a package or a block yet.", invalid.message
  end

  test "a step that reads a run input exports with its run inputs, and the extractor still refuses it" do
    @workflow.update!(config: { "inputs" => [ { "name" => "region", "label" => "Region", "type" => "aixle/string@1", "required" => true } ] })
    reader = create(:step, workflow: @workflow, name: "Report", position: 5, instructions: "Region: {{context:input.region}}")
    @transform.destroy

    workflow = export.package.definition["workflows"].sole
    assert_equal [ "region" ], workflow["run_inputs"].pluck("name")
    assert_includes workflow["steps"].sole["instructions"], "{{context:input.region}}"

    extractor = Modules::Composite::Extractor
    invalid = assert_raises(extractor::Invalid) { extractor.new(workflow: @workflow, step_ids: [ reader.id ], label: "Reports").manifest }
    assert_equal "Report: steps that read run inputs can't be put in a block yet", invalid.message
  end
end
