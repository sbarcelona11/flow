# frozen_string_literal: true

require "test_helper"

class StepTransformTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing",
                                                      snapshot_tools: [ { "name" => "ping", "annotations" => { "readOnlyHint" => true } } ])
  end

  def transform(**config)
    kind_config = { "target" => "transform", "expression" => "rows[0]", "arguments" => { "rows" => "{{context:rows}}" } }.merge(config.stringify_keys)
    Step.new(workflow: @workflow, name: "Shape", kind: "action", agent: nil, kind_config: kind_config)
  end

  def messages(step)
    with_feature(:workflow_action_steps, true, company: @company) { step.valid? }
    step.errors[:kind_config]
  end

  test "a transform is read whatever the request says" do
    step = transform(effect: "write")
    with_feature(:workflow_action_steps, true, company: @company) { step.save! }

    assert_equal "read", step.reload.kind_config["effect"]
  end

  test "a transform defaults its format and output name" do
    json = transform.tap { |step| with_feature(:workflow_action_steps, true, company: @company) { step.save! } }
    text = transform(output_format: "text").tap { |step| with_feature(:workflow_action_steps, true, company: @company) { step.save! } }

    assert_equal [ "json", "result.json" ], json.kind_config.values_at("output_format", "output_name")
    assert_equal [ "text", "result.txt" ], text.kind_config.values_at("output_format", "output_name")
    assert_equal [ { "name" => "result.json" } ], json.output_asset_specs
  end

  test "transform validation messages" do
    assert_includes messages(transform(expression: "foo bar")).first, "The expression can't be read at character 5"
    assert_includes messages(transform(output_format: "xml")), "output_format must be one of: json, text"
    assert_includes messages(transform(output_name: "a.txt")), "output_name must end in .json for a json result"
    assert_includes messages(transform(output_format: "text", output_name: "a.json")), "output_name must end in .txt or .md for a text result"
    assert_includes messages(transform(arguments: (1..21).to_h { |i| [ "a#{i}", "x" ] })), "a transform takes at most 20 inputs"
    assert_includes messages(transform(arguments: { "Rows" => "x" })), "input names must be lowercase words like rows or region"
    assert_empty messages(transform(output_format: "text", output_name: "a.md"))
  end

  test "expression is only for another target's step as an error" do
    step = Step.new(workflow: @workflow, name: "Ping", kind: "action", agent: nil,
                    kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "ping", "effect" => "read", "expression" => "x" })

    assert_includes messages(step), "expression is only for a transform"
  end

  test "a missing expression is asked for" do
    assert_includes messages(transform(expression: "")), "expression is required"
    assert_includes messages(transform(expression: nil)), "expression is required"
  end

  test "keys of another target are refused" do
    %w[method secret_id secret_header secret_prefix timeout_seconds max_bytes].each do |key|
      assert_includes messages(transform(key => 1)), "#{key} is only for a Read a URL step"
    end
    step = Step.new(workflow: @workflow, name: "Ping", kind: "action", agent: nil,
                    kind_config: { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "ping", "effect" => "read", "timeout_seconds" => 3 })
    assert_includes messages(step), "timeout_seconds is only for a Read a URL step"
  end

  test "existing targets keep their config" do
    built = { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "ping", "effect" => "read",
              "arguments" => { "a" => 1 }, "output_name" => "result.json" }
    step = Step.new(workflow: @workflow, name: "Ping", kind: "action", agent: nil, kind_config: built.deep_dup)
    with_feature(:workflow_action_steps, true, company: @company) { step.save! }

    assert_equal built, step.reload.kind_config
  end
end
