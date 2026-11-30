# frozen_string_literal: true

require "test_helper"

# The HTTP and MCP doors of branch_dependencies: strong params, key underscoring and the personal tools.
class WorkflowBranchDependenciesHttpTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project, name: "Branching")
    with_feature(:workflow_action_steps, true, company: @company) do
      with_feature(:workflow_control_nodes, true, company: @company) do
        @c = @workflow.steps.create!(name: "C", kind: "action", agent: nil,
                                     kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
        @a = @workflow.steps.create!(name: "A", kind: "agent", depends_on_step_ids: [ @c.id ], branch_dependencies: { @c.id.to_s => "then" })
      end
    end
    @token = @owner.regenerate_mcp_token!
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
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

  def save(steps)
    put api_v1_project_workflow_aggregate_path(@project, @workflow),
        params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Branching", steps: steps } }, as: :json
  end

  test "the builder save keeps draft keys in branch edges and returns them camelized" do
    sign_in_as(@owner)
    steps = [
      { id: @c.id, name: "C", kind: "action", kind_config: @c.kind_config },
      { id: @a.id, name: "A", dependsOnStepIds: [ @c.id ], branchDependencies: { @c.id.to_s => "then" } },
      { key: "new-1", name: "D", dependsOnStepIds: [ @c.id ], branchDependencies: { @c.id.to_s => "else" } },
      { key: "new-2", name: "E", dependsOnStepIds: [ "new-1" ] }
    ]
    enabled { save(steps) }

    assert_response :success
    assert_equal({ @c.id.to_s => "then" }, @a.reload.branch_dependencies)
    assert_equal({ @c.id.to_s => "else" }, @workflow.steps.not_deleted.find_by!(name: "D").branch_dependencies)
    assert_equal({ @c.id.to_s => "else" }, response.parsed_body["steps"].find { |s| s["name"] == "D" }["branchDependencies"])
    assert_nil response.parsed_body["steps"].find { |s| s["name"] == "E" }["branchDependencies"]
  end

  test "a draft key as an edge key is not underscored" do
    sign_in_as(@owner)
    steps = [
      { key: "new-1", name: "Cond", kind: "action", kindConfig: { target: "condition", expression: "a", arguments: { a: "{{context:a}}" } } },
      { key: "new-2", name: "After", dependsOnStepIds: [ "new-1" ], branchDependencies: { "new-1" => "then" } }
    ]
    enabled { save(steps) }

    assert_response :success, response.body
    cond = @workflow.steps.not_deleted.find_by!(name: "Cond")
    assert_equal({ cond.id.to_s => "then" }, @workflow.steps.not_deleted.find_by!(name: "After").branch_dependencies)
  end

  test "the builder save clears edges with an explicit null" do
    sign_in_as(@owner)
    steps = [ { id: @c.id, name: "C", kind: "action", kind_config: @c.kind_config },
              { id: @a.id, name: "A", dependsOnStepIds: [ @c.id ], branchDependencies: nil } ]
    enabled { save(steps) }

    assert_response :success
    assert_nil @a.reload.branch_dependencies
  end

  test "a branch map that is not an object is refused with a message, not a 500" do
    sign_in_as(@owner)
    [ [ "then" ], "then" ].each do |bad|
      enabled { save([ { id: @c.id, name: "C", kind: "action", kind_config: @c.kind_config }, { id: @a.id, name: "A", branchDependencies: bad } ]) }

      assert_response :unprocessable_entity
      assert_match(/not an object of step id to then or else/, response.body)
    end

    enabled do
      post api_v1_project_workflow_steps_path(@project, @workflow),
           params: { base_version: @workflow.reload.current_version_number, step: { name: "Odd", branch_dependencies: [ "then" ] } }, as: :json
    end
    assert_response :unprocessable_entity
    assert_match(/Branch edges must be an object/, response.body)
  end

  test "the single step API takes and returns branch edges" do
    sign_in_as(@owner)
    enabled do
      post api_v1_project_workflow_steps_path(@project, @workflow),
           params: { base_version: @workflow.reload.current_version_number,
                     step: { name: "Else side", depends_on_step_ids: [ @c.id ], branch_dependencies: { @c.id.to_s => "else" } } }, as: :json
    end

    assert_response :created
    assert_equal({ @c.id.to_s => "else" }, response.parsed_body["branchDependencies"])
    assert_equal({ @c.id.to_s => "else" }, @workflow.steps.not_deleted.find_by!(name: "Else side").branch_dependencies)
  end

  test "MCP get_workflow_step and get_workflow show the edges" do
    args = { project_id: @project.id, workflow_id: @workflow.id }

    assert_equal({ @c.id.to_s => "then" }, payload(call_tool("get_workflow_step", args.merge(step_id: @a.id)))["branch_dependencies"])
    listed = payload(call_tool("get_workflow", args))["steps"].find { |s| s["id"] == @a.id }
    assert_equal({ @c.id.to_s => "then" }, listed["branch_dependencies"])
  end

  test "MCP update_workflow_step changing only the name keeps the edges, and sets and clears them" do
    args = { project_id: @project.id, workflow_id: @workflow.id, step_id: @a.id }
    enabled do
      assert_not error?(call_tool("update_workflow_step", args.merge(name: "A renamed")))
      assert_equal({ @c.id.to_s => "then" }, @a.reload.branch_dependencies)

      assert_not error?(call_tool("update_workflow_step", args.merge(branch_dependencies: { @c.id.to_s => "else" })))
      assert_equal({ @c.id.to_s => "else" }, @a.reload.branch_dependencies)

      refused = call_tool("update_workflow_step", args.merge(depends_on_step_ids: []))
      assert error?(refused)
      assert_equal({ @c.id.to_s => "else" }, @a.reload.branch_dependencies)

      assert_not error?(call_tool("update_workflow_step", args.merge(depends_on_step_ids: [], branch_dependencies: nil)))
      assert_nil @a.reload.branch_dependencies
    end
  end

  test "MCP create_workflow_step takes and echoes the edges" do
    created = enabled do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Else side",
                                        depends_on_step_ids: [ @c.id ], branch_dependencies: { @c.id.to_s => "else" })
    end

    assert_not error?(created)
    assert_equal({ @c.id.to_s => "else" }, payload(created)["branch_dependencies"])
    assert_equal({ @c.id.to_s => "else" }, Step.find(payload(created)["id"]).branch_dependencies)
  end

  test "the step tools describe the condition target and branch_dependencies" do
    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      description = tool.tool_definition.input_schema.dig("properties", "kind_config", "description")

      assert_match(/condition \(Condition:/, description)
      assert_match(/branch_dependencies/, description)
    end
  end

  test "the step tools declare branch_dependencies" do
    [ PersonalTools::CreateWorkflowStep, PersonalTools::UpdateWorkflowStep ].each do |tool|
      property = tool.tool_definition.input_schema.dig("properties", "branch_dependencies")
      assert_equal({ "type" => "string", "enum" => %w[then else] }, property["additionalProperties"])
    end
  end
end
