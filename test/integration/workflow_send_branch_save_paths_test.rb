# frozen_string_literal: true

require "test_helper"

# Every door that writes a workflow's steps refuses a send or irreversible action that sits after both
# branches of a condition (Actions::Governance, run by Versions on every workflow write).
class WorkflowSendBranchSavePathsTest < ActionDispatch::IntegrationTest
  JOIN = "A send action can't run after both branches of Is LinkedIn on unless it is behind an approval that follows them: put it on one branch, or make it depend on an approval that follows the join."
  SEARCH_SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "string" } }, "required" => [ "query" ] }.freeze

  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project, name: "Branching")
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, snapshot_tools: [
      { "name" => "search", "input_schema" => SEARCH_SCHEMA, "annotations" => { "readOnlyHint" => true } }
    ])
    enabled do
      @c = add("Is LinkedIn on", kind: "action", agent: nil,
                                 kind_config: { "target" => "condition", "expression" => "a", "arguments" => { "a" => "{{context:a}}" } })
      @then_work = add("Then work", deps: [ @c ], branch: { @c => "then" })
      @else_work = add("Else work", deps: [ @c ], branch: { @c => "else" })
      @then_approval = add("Then approval", kind: "approval", agent: nil, deps: [ @then_work ], kind_config: { "timeout_seconds" => 3600 })
      @else_approval = add("Else approval", kind: "approval", agent: nil, deps: [ @else_work ], kind_config: { "timeout_seconds" => 3600 })
    end
    @token = @owner.regenerate_mcp_token!
  end

  def enabled(&)
    with_feature(:workflow_action_steps, true, company: @company) { with_feature(:workflow_control_nodes, true, company: @company, &) }
  end

  def add(name, deps: [], branch: nil, **attrs)
    @workflow.steps.create!(name: name, depends_on_step_ids: deps.map(&:id),
                            branch_dependencies: branch&.to_h { |step, verdict| [ step.id.to_s, verdict ] }, **attrs)
  end

  def send_config = { "target" => "mcp_tool", "mcp_server_id" => @server.id, "tool" => "search", "arguments" => { "query" => "x" }, "effect" => "send" }

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")

  def existing_steps
    [ @c, @then_work, @else_work, @then_approval, @else_approval ].map do |step|
      { id: step.id, name: step.name, kind: step.kind, kindConfig: step.kind_config, dependsOnStepIds: step.depends_on_step_ids,
        branchDependencies: step.branch_dependencies }
    end
  end

  test "the builder save refuses a send after both branches and saves nothing" do
    sign_in_as(@owner)
    send_step = { key: "new-1", name: "Send", kind: "action", kindConfig: send_config, dependsOnStepIds: [ @then_approval.id, @else_approval.id ] }
    enabled do
      put api_v1_project_workflow_aggregate_path(@project, @workflow),
          params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Branching", steps: existing_steps + [ send_step ] } }, as: :json
    end

    assert_response :unprocessable_entity
    assert_includes response.body, JOIN
    assert_not @workflow.steps.not_deleted.exists?(name: "Send")
  end

  test "the builder save accepts a send on one branch after its own approval" do
    sign_in_as(@owner)
    send_step = { key: "new-1", name: "Send", kind: "action", kindConfig: send_config, dependsOnStepIds: [ @then_approval.id ] }
    enabled do
      put api_v1_project_workflow_aggregate_path(@project, @workflow),
          params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Branching", steps: existing_steps + [ send_step ] } }, as: :json
    end

    assert_response :success, response.body
  end

  test "the builder save accepts a send behind an approval that follows the join of both branches" do
    sign_in_as(@owner)
    join = { key: "new-1", name: "Join", kind: "agent", dependsOnStepIds: [ @then_work.id, @else_work.id ] }
    gate = { key: "new-2", name: "Gate", kind: "approval", kindConfig: { "timeout_seconds" => 3600 }, dependsOnStepIds: [ "new-1" ] }
    send_step = { key: "new-3", name: "Send", kind: "action", kindConfig: send_config, dependsOnStepIds: [ "new-2" ] }
    enabled do
      put api_v1_project_workflow_aggregate_path(@project, @workflow),
          params: { base_version: @workflow.reload.current_version_number, aggregate: { name: "Branching", steps: existing_steps + [ join, gate, send_step ] } }, as: :json
    end

    assert_response :success, response.body
    assert @workflow.steps.not_deleted.exists?(name: "Send")
  end

  test "the step API refuses a send after both branches" do
    sign_in_as(@owner)
    enabled do
      post api_v1_project_workflow_steps_path(@project, @workflow),
           params: { base_version: @workflow.reload.current_version_number,
                     step: { name: "Send", kind: "action", kind_config: send_config, depends_on_step_ids: [ @then_approval.id, @else_approval.id ] } },
           as: :json
    end

    assert_response :unprocessable_entity
    assert_includes response.body, JOIN
    assert_not @workflow.steps.not_deleted.exists?(name: "Send")
  end

  test "the step API refuses an update that moves a send to a join" do
    sign_in_as(@owner)
    send_step = enabled { add("Send", kind: "action", agent: nil, deps: [ @then_approval ], kind_config: send_config) }
    enabled do
      put api_v1_project_workflow_step_path(@project, @workflow, send_step),
          params: { base_version: @workflow.reload.current_version_number,
                    step: { depends_on_step_ids: [ @then_approval.id, @else_approval.id ] } }, as: :json
    end

    assert_response :unprocessable_entity
    assert_includes response.body, JOIN
    assert_equal [ @then_approval.id ], send_step.reload.depends_on_step_ids
  end

  test "MCP create_workflow_step and update_workflow_step refuse a send after both branches" do
    refused = enabled do
      call_tool("create_workflow_step", project_id: @project.id, workflow_id: @workflow.id, name: "Send", kind: "action",
                                        kind_config: send_config, depends_on_step_ids: [ @then_approval.id, @else_approval.id ])
    end
    assert refused.dig("result", "isError")
    assert_includes text(refused), JOIN

    send_step = enabled { add("Send", kind: "action", agent: nil, deps: [ @then_approval ], kind_config: send_config) }
    moved = enabled do
      call_tool("update_workflow_step", project_id: @project.id, workflow_id: @workflow.id, step_id: send_step.id,
                                        depends_on_step_ids: [ @then_approval.id, @else_approval.id ])
    end
    assert moved.dig("result", "isError")
    assert_includes text(moved), JOIN
    assert_equal [ @then_approval.id ], send_step.reload.depends_on_step_ids
  end

  test "reverting to a version that holds a send after both branches is refused" do
    send_step = enabled { add("Send", kind: "action", agent: nil, deps: [ @then_approval ], kind_config: send_config) }
    enabled { Versions.save!(@workflow, actor: Versions::Actor.system) { @workflow.update!(description: "first") } }
    version = @workflow.reload.latest_version
    snapshot = version.snapshot.deep_dup
    snapshot["steps"].find { |step| step["name"] == "Send" }["depends_on_step_ids"] = [ @then_approval.id, @else_approval.id ]
    EntityVersion.where(id: version.id).update_all(snapshot: snapshot)
    version.reload
    enabled { Versions.save!(@workflow, actor: Versions::Actor.system) { @workflow.update!(description: "later") } }

    error = enabled do
      assert_raises(ActiveRecord::RecordInvalid) { Versions.revert!(@workflow, to: version, actor: Versions::Actor.system) }
    end

    assert_includes error.record.errors[:base], JOIN
    assert_equal [ @then_approval.id ], send_step.reload.depends_on_step_ids
  end

  test "a duplicate keeps a valid graph and does not create a join send from an invalid source" do
    enabled { add("Send", kind: "action", agent: nil, deps: [ @then_approval ], kind_config: send_config) }
    copy = enabled { WorkflowDuplicator.new(@workflow, target_scope: @project, actor: Versions::Actor.system).duplicate! }
    copied_send = copy.steps.not_deleted.find_by!(name: "Send")
    copied_condition = copy.steps.not_deleted.find_by!(name: "Is LinkedIn on")
    assert_equal({ copied_condition.id.to_s => "then" }, copy.steps.not_deleted.find_by!(name: "Then work").branch_dependencies)
    assert_equal [ copy.steps.not_deleted.find_by!(name: "Then approval").id ], copied_send.depends_on_step_ids

    @workflow.steps.not_deleted.find_by!(name: "Send").update_columns(depends_on_step_ids: [ @then_approval.id, @else_approval.id ])
    count = Workflow.count
    error = enabled { assert_raises(ActiveRecord::RecordInvalid) { WorkflowDuplicator.new(@workflow.reload, target_scope: @project, actor: Versions::Actor.system).duplicate! } }

    assert_includes error.record.errors[:base], JOIN
    assert_equal count, Workflow.count
  end
end
