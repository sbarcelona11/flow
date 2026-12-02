# frozen_string_literal: true

require "test_helper"

class Workflows::BodyEstimateTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @connector = create(:api_connector, scope: @project, name: "billing")
    @cheap = create(:api_operation, api_connector: @connector, name: "get_invoice", cost_cents: 7, effect: "read")
    @mail = create(:api_operation, api_connector: @connector, name: "send_invoice", cost_cents: 11, effect: "send")
    @body = create(:workflow, scope: @project, name: "Body")
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @project.company) { with_feature(:workflow_control_nodes, true, company: @project.company, &) }
  end

  def action(workflow, operation, effect, position)
    enabled { create_action(workflow, operation, effect, position) }
  end

  def create_action(workflow, operation, effect, position)
    create(:step, workflow: workflow, name: "Call #{position}", position: position, kind: "action",
                  kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => effect, "arguments" => {} })
  end

  test "an empty body costs nothing and only reads" do
    assert_equal({ cents: 0, agents: false, effect: "read" }, Workflows::BodyEstimate.of(@body))
  end

  test "the priced actions add up and the strictest effect wins" do
    action(@body, @cheap, "read", 1)
    action(@body, @mail, "send", 2)

    assert_equal({ cents: 18, agents: false, effect: "send" }, Workflows::BodyEstimate.of(@body))
  end

  test "data steps cost nothing and an agent step is flagged" do
    enabled { create(:step, workflow: @body, name: "Shape", position: 1, kind: "action", kind_config: { "target" => "transform", "expression" => "a", "arguments" => {} }) }
    assert_equal({ cents: 0, agents: false, effect: "read" }, Workflows::BodyEstimate.of(@body))

    create(:step, workflow: @body, name: "Write", position: 2)
    assert Workflows::BodyEstimate.of(@body)[:agents]
  end

  test "a deleted step is not counted" do
    action(@body, @cheap, "read", 1).soft_delete!

    assert_equal 0, Workflows::BodyEstimate.of(@body)[:cents]
  end

  test "a nested body counts in, once per step that runs it" do
    inner = create(:workflow, scope: @project, name: "Inner")
    action(inner, @mail, "send", 1)
    enabled { 2.times { |n| create(:step, workflow: @body, name: "Run inner #{n}", position: n + 1, kind: "run_workflow", kind_config: { "workflow_id" => inner.id }) } }

    assert_equal({ cents: 22, agents: false, effect: "send" }, Workflows::BodyEstimate.of(@body))
  end

  test "loops lists each For each step with its cap and what one item costs" do
    action(@body, @mail, "send", 1)
    @body.update!(config: { "inputs" => [ { "name" => "item", "label" => "Client", "type" => "aixle/record@1", "required" => true } ] })
    parent = create(:workflow, scope: @project, name: "Parent")
    loop_step = enabled do
      create(:step, workflow: parent, name: "Each", position: 1, kind: "run_workflow",
                    kind_config: { "workflow_id" => @body.id, "for_each" => { "items" => { "context" => "input.list" }, "max_items" => 7 } })
    end
    enabled { create(:step, workflow: parent, name: "Once", position: 2, kind: "run_workflow", kind_config: { "workflow_id" => @body.id, "inputs" => { "item" => { "literal" => "{}" } } }) }

    assert_equal [ { step_id: loop_step.id, step_name: "Each", body_name: "Body", max_items: 7, cents: 11, agents: false } ],
                 Workflows::BodyEstimate.loops(parent)
  end
end
