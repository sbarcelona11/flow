# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::Workflows::LoopBodiesControllerTest < ActionDispatch::IntegrationTest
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
    @summarise.update!(instructions: "SECRET-INSTRUCTIONS {{output:#{@fetch.id}:invoice.json}}", canvas_position: { "x" => 400, "y" => 300 })
    result = ::Workflows::LoopExtractor.new(workflow: @workflow, step_ids: [ @summarise.id ], user: @owner, name: "Per client",
                                            items: { "step_id" => @list.id, "file" => "clients.json" }).call
    @body = result[:body]
    @node = result[:node]
  end

  teardown { teardown_authz }

  def read(step_id = @node.id, workflow: @workflow, project: @project)
    get company_project_workflow_loop_body_path(project.company.slug, project, workflow), params: { step_id: step_id }, as: :json
  end

  test "an unauthenticated visitor is sent to log in" do
    read
    assert_redirected_to login_path
  end

  test "the read is a project read" do
    assert_project_read { read }
  end

  test "returns the structure and nothing else" do
    sign_in_as(@viewer)
    read
    assert_response :success
    json = response.parsed_body
    copy = @body.steps.not_deleted.sole
    assert_equal %w[available bodyId editPath name steps], json.keys.sort
    assert_equal [ @body.id, "Invoices / Per client", true, builder_company_project_workflow_path(@project, @body) ],
                 json.values_at("bodyId", "name", "available", "editPath")
    assert_equal [ { "key" => copy.id.to_s, "name" => "Summarise", "kind" => "agent", "position" => { "x" => 0, "y" => 0 }, "dependsOn" => [] } ], json["steps"]
    assert_no_match(/SECRET-INSTRUCTIONS|kind_config|instructions/, response.body)
  end

  test "a step that is not a loop step of this workflow is a 404" do
    sign_in_as(@owner)
    read(@list.id)
    assert_response :not_found
    other = create(:workflow, scope: @project)
    foreign_node = create(:step, workflow: other, position: 1, kind: "run_workflow", kind_config: @node.kind_config)
    read(foreign_node.id)
    assert_response :not_found
    plain = create(:step, workflow: @workflow, position: 50, kind: "approval")
    plain.update_columns(kind: "run_workflow", kind_config: @node.kind_config.except("for_each"))
    read(plain.id)
    assert_response :not_found
    read([ @node.id ])
    assert_response :not_found
    read({ "a" => @node.id })
    assert_response :not_found
    read(99_999_999)
    assert_response :not_found
  end

  test "an archived body reads as not available, with no steps and no name" do
    @body.update_columns(deleted_at: Time.current)
    sign_in_as(@owner)
    read
    assert_response :success
    assert_equal({ "bodyId" => @body.id, "name" => nil, "available" => false, "steps" => [], "editPath" => nil }, response.parsed_body)
  end

  test "a draft body reads as not available" do
    draft = create(:workflow, scope: @project, name: "Draft body")
    draft.update_columns(draft_of_id: @workflow.id)
    @node.update_columns(kind_config: @node.kind_config.merge("workflow_id" => draft.id))
    sign_in_as(@owner)
    read
    assert_response :success
    assert_equal({ "bodyId" => draft.id, "name" => nil, "available" => false, "steps" => [], "editPath" => nil }, response.parsed_body)
  end

  test "a body of another project reads as not available" do
    other = create(:project, company: @company, owner: @owner)
    foreign_body = create(:workflow, scope: other, name: "Secret other body")
    @node.update_columns(kind_config: @node.kind_config.merge("workflow_id" => foreign_body.id))
    sign_in_as(@owner)
    read
    assert_response :success
    refute response.parsed_body["available"]
    assert_no_match(/Secret other body/, response.body)
  end

  test "another project's workflow is a 404" do
    other = create(:project, company: @company, owner: @owner)
    foreign = create(:workflow, scope: other)
    sign_in_as(@owner)
    read(workflow: foreign)
    assert_response :not_found
  end
end
