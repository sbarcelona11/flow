# frozen_string_literal: true

require "test_helper"

class Connectors::Transports::ConditionTest < ActiveSupport::TestCase
  setup { @project = create(:project, :standalone) }

  def transport = Connectors::Registry.fetch(:condition).new

  def call(expression, inputs)
    context = Connectors::Context.new(project: @project, user: nil, step_run_id: 1, run_id: 2, kind_config: { "expression" => expression })
    transport.call(connection: @project, operation: transport.operations(@project).first, arguments: inputs, context: context)
  end

  test "it is registered for the condition target as a read" do
    assert_equal Connectors::Transports::Condition, Connectors::Registry.for_target("condition")
    assert_equal "read", transport.operations(@project).first.base_effect
  end

  test "golden predicates give a boolean result" do
    { "a > `2`" => [ { "a" => 3 }, true ], "contains(tags, 'x')" => [ { "tags" => %w[y] }, false ],
      "enabled && length(networks) > `0`" => [ { "enabled" => true, "networks" => [ "li" ] }, true ] }.each do |expression, (inputs, expected)|
      assert_equal({ "result" => expected }, call(expression, inputs).structured, expression)
    end
  end

  test "anything but true or false fails strictly" do
    { "a" => [ { "a" => 1 }, "a number" ], "b" => [ { "b" => "yes" }, "text" ], "c" => [ {}, "nothing" ],
      "d" => [ { "d" => [] }, "a list" ], "e" => [ { "e" => { "x" => 1 } }, "a record" ] }.each do |expression, (inputs, type)|
      result = call(expression, inputs)
      assert_equal "The condition gave #{type}, not true or false", result.error
      assert_not result.ok?
    end
  end

  test "a failing expression gives the evaluator's error" do
    assert_match(/The expression failed/, call("round(a, `2`)", { "a" => [] }).error)
  end

  test "a hostile input stays data" do
    assert_equal({ "result" => false }, call("a == 'x'", { "a" => "{{context:secrets.token}}" }).structured)
  end
end
