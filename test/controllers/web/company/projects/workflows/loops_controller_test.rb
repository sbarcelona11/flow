# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::Workflows::LoopsControllerTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix
  include CompositeHelper

  setup do
    setup_project_authz_personas
    @user = @owner
    [ :workflow_action_steps, :automations_canvas, :workflow_control_nodes ].each { |flag| enable_company_feature(flag, @company) }
    @connector = create(:api_connector, scope: @project, name: "billing")
    @operation = create(:api_operation, api_connector: @connector, name: "get_invoice")
    @workflow = create(:workflow, scope: @project, name: "Invoices")
    build_pipeline
    @list = create(:step, workflow: @workflow, name: "List clients", position: 10, kind: "action",
                          kind_config: rest_config("read", "output_name" => "clients.json"))
    create(:agent_credential, user: @owner, company: @company)
    @items = { step_id: @list.id, file: "clients.json" }
  end

  teardown { teardown_authz }

  def body(overrides = {})
    { step_ids: [ @summarise.id ], items: @items, name: "Per client" }.merge(overrides)
  end

  def preview(params = body, workflow: @workflow, project: @project)
    post preview_company_project_workflow_loops_path(project.company.slug, project, workflow), params: params, as: :json
  end

  def row_counts = [ Workflow.count, Step.unscoped.count, EntityVersion.count ]

  test "an unauthenticated visitor gets the flag gate's 404, as it fails closed without a company" do
    preview
    assert_response :not_found
  end

  test "preview is a project write: viewers are refused, strangers and other companies see nothing" do
    assert_project_write(allowed: :success) { preview }
  end

  test "create is a project write" do
    sign_in_as(@viewer)
    assert_no_difference -> { Workflow.count } do
      post company_project_workflow_loops_path(@project, @workflow), params: body, as: :json
    end
    assert_response :redirect
    assert_equal DENIAL_ALERT, flash[:alert]
    sign_in_as(@stranger)
    post company_project_workflow_loops_path(@project, @workflow), params: body, as: :json
    assert_response :not_found
  end

  test "both answer 404 while the flag is off" do
    FeatureFlag.find_by!(key: "workflow_control_nodes").overrides.update_all(enabled: false)
    Current.feature_snapshot = nil
    sign_in_as(@owner)
    preview
    assert_response :not_found
  end

  test "malformed step_ids and items are a 422, never a 500" do
    sign_in_as(@owner)
    [ body(step_ids: "7"), body(step_ids: { "a" => 1 }), body(step_ids: [ { "a" => 1 } ]), body(items: "x"), body(items: [ 1 ]),
      body(name: { "a" => 1 }), body(item_key: [ "x" ]), body.except(:step_ids), body.except(:items) ].each do |params|
      preview(params)
      assert_response :unprocessable_content, params.inspect
      assert_kind_of String, response.parsed_body["error"]
    end
    post company_project_workflow_loops_path(@project, @workflow), params: body(step_ids: "7"), as: :json
    assert_response :unprocessable_content
  end

  test "a refusal of the extractor is a 422 with its sentence" do
    sign_in_as(@owner)
    preview(body(name: ""))
    assert_response :unprocessable_content
    assert_equal "Give the loop a name.", response.parsed_body["error"]
  end

  test "another project's workflow is a 404" do
    other = create(:project, company: @company, owner: @owner)
    foreign = create(:workflow, scope: other)
    sign_in_as(@owner)
    preview(workflow: foreign)
    assert_response :not_found
  end

  test "a step of another workflow is refused and writes nothing" do
    other_step = create(:step, workflow: create(:workflow, scope: @project), position: 1)
    sign_in_as(@owner)
    before = row_counts
    post company_project_workflow_loops_path(@project, @workflow), params: body(step_ids: [ other_step.id ]), as: :json
    assert_equal before, row_counts
    assert_response :unprocessable_content
  end

  test "preview returns the plan and writes nothing" do
    sign_in_as(@owner)
    before = row_counts
    preview
    assert_equal before, row_counts
    assert_response :success
    plan = response.parsed_body["plan"]
    assert_equal [ "summarise" ], plan["bodySteps"].map { |step| step["key"] }
    assert_equal "item", plan["bodyInputs"].first["name"]
    assert_predicate @summarise.reload, :present?
    assert_nil @summarise.deleted_at
  end

  test "preview is limited to 60 a minute per user" do
    sign_in_as(@owner)
    limits = ActiveSupport::Cache::MemoryStore.new
    store = Web::Company::Projects::Workflows::LoopsController.cache_store
    store.stub(:increment, ->(*args, **options) { limits.increment(*args, **options) }) do
      60.times { preview }
      assert_response :success
      preview
    end
    assert_response :too_many_requests
  end

  test "the plan camelizes its fixed fields and leaves user-named keys joinable with their values" do
    condition = create(:step, workflow: @workflow, name: "Check totals", position: 20, kind: "action",
                              kind_config: { "target" => "condition", "expression" => "a", "arguments" => {} })
    inside = create(:step, workflow: @workflow, name: "On then", position: 21, instructions: "Go", depends_on_step_ids: [ condition.id ],
                           branch_dependencies: { condition.id.to_s => "then" })
    sign_in_as(@owner)
    preview(body(step_ids: [ condition.id, inside.id, @summarise.id ]))
    assert_response :success
    plan = response.parsed_body["plan"]
    steps = plan["bodySteps"].index_by { |step| step["key"] }
    assert_equal %w[check_totals on_then summarise], steps.keys.sort
    assert_equal [ "check_totals" ], steps.fetch("on_then")["branchDependencies"].keys
    assert_equal [ "check_totals" ], steps.fetch("on_then")["dependsOn"]
    names = plan["bodyInputs"].map { |input| input["name"] } - [ "item" ]
    assert_equal [ "fetch_invoice_invoice" ], names
    assert_equal names, plan["node"]["kindConfig"]["inputs"].keys
    assert plan["node"]["kindConfig"].key?("for_each")
  end

  test "create makes the body and the loop step and returns the plan" do
    sign_in_as(@owner)
    assert_difference -> { Workflow.count }, 1 do
      post company_project_workflow_loops_path(@project, @workflow), params: body, as: :json
    end
    assert_response :created
    json = response.parsed_body
    body_workflow = Workflow.find(json["bodyId"])
    assert_equal "Invoices / Per client", body_workflow.name
    node = Step.find(json["nodeStepId"])
    assert_equal [ @workflow.id, "run_workflow", body_workflow.id ], [ node.workflow_id, node.kind.to_s, node.kind_config["workflow_id"] ]
    assert_equal [ "summarise" ], json["plan"]["bodySteps"].map { |step| step["key"] }
    assert_not_nil @summarise.reload.deleted_at
  end
end
