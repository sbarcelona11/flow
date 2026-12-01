# frozen_string_literal: true

require "test_helper"

# The HTTP and MCP doors of the run_workflow kind: strong params, key underscoring, the flag and the personal tools.
class WorkflowRunWorkflowHttpTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    inputs = [ { "name" => "client_name", "label" => "Client", "type" => "aixle/string@1", "required" => true } ]
    @body = create(:workflow, scope: @project, name: "Report", config: { "inputs" => inputs })
    @write = create(:step, workflow: @body, name: "Write", position: 1, output_asset_specs: [ { "name" => "report.md" } ])
    @workflow = create(:workflow, scope: @project, name: "Monthly")
    @token = @owner.regenerate_mcp_token!
  end

  def enabled(logic: true, &)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, logic, company: @company, &) }
  end

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def error?(body) = body.dig("result", "isError")

  def kind_config
    { workflow_id: @body.id, inputs: { client_name: { literal: "Acme" } }, collect: [ { step_key: @write.id.to_s, output_name: "report.md" } ],
      budget_cents: 300, output_name: "reports" }
  end

  def save(steps)
    put api_v1_project_workflow_aggregate_path(@project, @workflow),
        params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Monthly", steps: steps } }, as: :json
  end

  test "the builder save keeps the settings, with the input names verbatim, and returns them camelized" do
    sign_in_as(@owner)
    camel = { workflowId: @body.id, inputs: { client_name: { literal: "Acme" } },
              collect: [ { stepKey: @write.id.to_s, outputName: "report.md" } ], budgetCents: 300, outputName: "reports" }
    enabled { save([ { key: "new-1", name: "Run report", kind: "run_workflow", kindConfig: camel } ]) }

    assert_response :success, response.body
    step = @workflow.steps.not_deleted.find_by!(name: "Run report")
    assert_equal "run_workflow", step.kind
    assert_equal({ "workflow_id" => @body.id, "inputs" => { "client_name" => { "literal" => "Acme" } },
                   "collect" => [ { "step_key" => @write.id.to_s, "output_name" => "report.md" } ], "budget_cents" => 300, "output_name" => "reports" },
                 step.kind_config)
    returned = response.parsed_body["steps"].find { |s| s["name"] == "Run report" }
    assert_equal "run_workflow", returned["kind"]
    assert_equal({ "client_name" => { "literal" => "Acme" } }, returned.dig("kindConfig", "inputs"))
    assert_not returned["kindConfig"].key?("_preserveKeys")
    assert_equal @body.id, returned.dig("kindConfig", "workflowId")
  end

  test "the builder save refuses the kind without the flag" do
    sign_in_as(@owner)
    enabled(logic: false) { save([ { key: "new-1", name: "Run report", kind: "run_workflow", kindConfig: { workflowId: @body.id, inputs: { client_name: { literal: "Acme" } } } } ]) }

    assert_response :unprocessable_entity
    assert_match(/Logic nodes are not enabled for this company/, response.body)
    assert_empty @workflow.steps.not_deleted.where(kind: "run_workflow")
  end

  def loop_body
    inputs = [ { "name" => "item", "label" => "Item", "type" => "aixle/record@1", "required" => true } ]
    @loop_body ||= create(:workflow, scope: @project, name: "Per item", config: { "inputs" => inputs })
  end

  test "the builder save keeps the For each settings, rewrites the list's draft step key and returns them camelized" do
    sign_in_as(@owner)
    enabled do
      save([ { key: "new-1", name: "List", kind: "agent", outputAssetSpecs: [ { name: "list.json" } ] },
             { key: "new-2", name: "Each", kind: "run_workflow", dependsOnStepIds: [ "new-1" ],
               kindConfig: { workflowId: loop_body.id,
                             forEach: { items: { output: { step: "new-1", file: "list.json" } }, itemKey: "id", maxItems: 40, maxParallel: 2, onItemFailure: "fail_fast" } } } ])
    end

    assert_response :success, response.body
    list = @workflow.steps.not_deleted.find_by!(name: "List")
    each = @workflow.steps.not_deleted.find_by!(name: "Each")
    assert_equal({ "items" => { "output" => { "step" => list.id, "file" => "list.json" } }, "item_key" => "id", "max_items" => 40, "max_parallel" => 2, "on_item_failure" => "fail_fast" },
                 each.kind_config["for_each"])
    returned = response.parsed_body["steps"].find { |s| s["name"] == "Each" }
    assert_equal({ "items" => { "output" => { "step" => list.id, "file" => "list.json" } }, "itemKey" => "id", "maxItems" => 40, "maxParallel" => 2, "onItemFailure" => "fail_fast" },
                 returned.dig("kindConfig", "forEach"))
    assert_equal [ "run/items.json" ], returned["outputAssetSpecs"].pluck("name")
    assert_equal [ "run/items.json" ], each.output_asset_specs.pluck("name")
  end

  test "the builder save refuses a For each whose body has no item input or whose cap is out of range" do
    sign_in_as(@owner)
    enabled { save([ { key: "new-1", name: "Run", kind: "run_workflow", kindConfig: { workflowId: @body.id, inputs: { client_name: { literal: "x" } }, forEach: { items: { context: "input.list" } } } } ]) }

    assert_response :unprocessable_entity
    assert_match(/needs a run input named item that takes a record/, response.body)

    enabled { save([ { key: "new-1", name: "Run", kind: "run_workflow", kindConfig: { workflowId: loop_body.id, forEach: { items: { context: "input.list" }, maxItems: 101 } } } ]) }

    assert_response :unprocessable_entity
    assert_match(/max_items must be a whole number from 1 to 100/, response.body)
  end

  test "MCP create_workflow_step carries for_each and refuses a credential in it" do
    config = { workflow_id: loop_body.id, for_each: { items: { context: "input.list" }, item_key: "id" } }.deep_stringify_keys
    created = enabled { call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Each", kind: "run_workflow", kind_config: config) }

    assert_not error?(created), created.to_s
    assert_equal({ "items" => { "context" => "input.list" }, "item_key" => "id", "max_items" => 25, "max_parallel" => 3, "on_item_failure" => "continue" },
                 Step.find(payload(created)["id"]).kind_config["for_each"])
    assert_equal [ "run/items.json" ], payload(created)["output_asset_specs"].pluck("name")

    leaked = enabled do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Each 2", kind: "run_workflow",
                                        kind_config: config.deep_merge("for_each" => { "item_key" => "`\"sk-ant-api03-#{'a' * 40}\"`" }))
    end
    assert error?(leaked), leaked.to_s
  end

  test "the single step API takes and returns the settings" do
    sign_in_as(@owner)
    enabled do
      post api_v1_project_workflow_steps_path(@project, @workflow),
           params: { base_version: @workflow.reload.current_version_number, step: { name: "Run report", kind: "run_workflow", kind_config: kind_config } }, as: :json
    end

    assert_response :created, response.body
    assert_equal @body.id, response.parsed_body.dig("kindConfig", "workflowId")
    assert_equal "reports/report.md", @workflow.steps.not_deleted.find_by!(name: "Run report").output_asset_specs.first["name"]
  end

  test "MCP create_workflow_step, get_workflow_step and update_workflow_step carry the settings" do
    created = enabled do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Run report", kind: "run_workflow",
                                        kind_config: kind_config.deep_stringify_keys)
    end
    assert_not error?(created), created.to_s
    id = payload(created)["id"]
    assert_equal @body.id, payload(created).dig("kind_config", "workflow_id")

    args = { project_id: @project.id, workflow_id: @workflow.id, step_id: id }
    assert_equal "Acme", payload(call_tool("get_workflow_step", args)).dig("kind_config", "inputs", "client_name", "literal")

    enabled { assert_not error?(call_tool("update_workflow_step", args.merge(name: "Run report again"))) }
    assert_equal kind_config.deep_stringify_keys, Step.find(id).kind_config
  end

  test "MCP refuses the kind without the flag and a credential in an input" do
    refused = enabled(logic: false) do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Run", kind: "run_workflow", kind_config: kind_config.deep_stringify_keys)
    end
    assert error?(refused)

    leaked = enabled do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Run", kind: "run_workflow",
                                        kind_config: kind_config.deep_merge(inputs: { client_name: { literal: "sk-ant-api03-#{'a' * 40}" } }).deep_stringify_keys)
    end
    assert error?(leaked), leaked.to_s
    assert_match(/credential/, leaked.dig("result", "content").pluck("text").join(" "))
  end

  test "the step tools name the run_workflow kind and its settings" do
    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      schema = tool.tool_definition.input_schema["properties"]

      assert_includes schema.dig("kind", "enum"), "run_workflow"
      assert_match(/run_workflow step takes workflow_id/, schema.dig("kind_config", "description"))
      assert_match(/workflow_id/, schema.dig("kind_config", "description"))
      assert_match(/for_each \(\{items:/, schema.dig("kind_config", "description"))
    end
  end

  test "the personal MCP guide documents the kind" do
    assert_match(/run_workflow/, Tools::PersonalMCPGuides::INSTRUCTIONS)
    assert_match(/`for_each`/, Tools::PersonalMCPGuides::INSTRUCTIONS)
  end
end
