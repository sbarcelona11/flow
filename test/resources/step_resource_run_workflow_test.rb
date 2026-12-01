# frozen_string_literal: true

require "test_helper"

class StepResourceRunWorkflowTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @workflow = create(:workflow, scope: @project)
    inputs = [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Body", config: { "inputs" => inputs })
    @run = enabled do
      create(:step, workflow: @workflow, name: "Run", kind: "run_workflow",
                    kind_config: { "workflow_id" => @body.id, "inputs" => { "client_name" => { "literal" => "Acme" } } })
    end
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @project.company) { with_feature(:workflow_control_nodes, true, company: @project.company, &) }
  end

  test "a Run a workflow step exposes the effect of its body" do
    assert_equal "read", StepResource.new(@run).to_h["derivedEffect"]

    connector = create(:api_connector, scope: @project, name: "billing")
    operation = create(:api_operation, api_connector: connector, name: "send_invoice", effect: "send")
    enabled do
      create(:step, workflow: @body, name: "Send", position: 1, kind: "action",
                    kind_config: { "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "send", "arguments" => {} })
    end

    assert_equal "send", StepResource.new(@run.reload).to_h["derivedEffect"]
  end

  test "any other step has no derived effect" do
    assert_nil StepResource.new(create(:step, workflow: @workflow, name: "Plain", position: 9)).to_h["derivedEffect"]
  end

  test "a body that is gone has no derived effect" do
    @body.update_columns(deleted_at: Time.current)

    assert_nil StepResource.new(@run).to_h["derivedEffect"]
  end

  test "the input names leave verbatim and the settings camelized" do
    config = StepResource.new(@run).to_h["kindConfig"]

    assert_equal @body.id, config["workflowId"]
    assert_equal({ "client_name" => { "literal" => "Acme" } }, config["inputs"])
  end
end
