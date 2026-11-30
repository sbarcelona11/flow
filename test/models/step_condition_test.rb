# frozen_string_literal: true

require "test_helper"

class StepConditionTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project = create(:project, company: @company, owner: create(:user, company: @company))
    @workflow = create(:workflow, scope: @project)
  end

  def condition(**config)
    kind_config = { "target" => "condition", "expression" => "a > `1`", "arguments" => { "a" => "{{context:a}}" } }.merge(config.stringify_keys)
    Step.new(workflow: @workflow, name: "Check", kind: "action", agent: nil, kind_config: kind_config)
  end

  def enabled(step, action: true, logic: true)
    with_feature(:workflow_action_steps, action, company: @company) do
      with_feature(:workflow_control_nodes, logic, company: @company) { yield step }
    end
  end

  def messages(step)
    enabled(step) { step.valid? }
    step.errors[:kind_config]
  end

  test "a condition needs the logic flag" do
    step = condition
    enabled(step, logic: false) { step.valid? }
    assert_includes step.errors[:kind], "Logic nodes are not enabled for this company."

    other = condition
    enabled(other) { other.valid? }
    assert_empty other.errors[:kind]
  end

  test "a condition still needs the action flag" do
    step = condition
    enabled(step, action: false) { step.valid? }
    assert_includes step.errors[:kind], "Action steps are not enabled for this company."
  end

  test "the transform limits apply" do
    assert_includes messages(condition(arguments: (1..21).to_h { |i| [ "a#{i}", "x" ] })), "a condition takes at most 20 inputs"
    assert_includes messages(condition(arguments: { "Rows" => "x" })), "input names must be lowercase words like rows or region"
    assert_includes messages(condition(expression: "foo bar")).first, "The expression can't be read at character 5"
    assert_includes messages(condition(expression: "")), "expression is required"
    assert_includes messages(condition(output_name: "a.txt")), "output_name must end in .json for a condition"
    assert_includes messages(condition(output_format: "json")), "output_format is only for a transform"
    assert_empty messages(condition)
  end

  test "an expression over 4096 bytes is refused by the model and the contract schema" do
    long = "a == '#{'x' * 4090}'"
    assert_operator long.bytesize, :>, 4096
    assert_includes messages(condition(expression: long)), "expression must be at most 4096 bytes"
    assert_empty messages(condition(expression: "a == '#{'x' * 4000}'"))
    schema = Nodes::Contract::SETTINGS.fetch("action:condition")
    assert_equal 4096, schema.dig("properties", "expression", "maxLength")
  end

  test "effect is always read and the output defaults to condition.json" do
    step = condition(effect: "send")
    enabled(step) { step.save! }

    assert_equal [ "read", "condition.json" ], step.reload.kind_config.values_at("effect", "output_name")
    assert_equal [ { "name" => "condition.json" } ], step.output_asset_specs
  end
end
