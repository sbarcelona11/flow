# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::StepUpgradesTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    enable_company_feature(:workflow_action_steps, @company)
    connector = create(:api_connector, scope: @project, name: "Px")
    @list = create(:api_operation, api_connector: connector, name: "list_items",
                                   input_schema: { "type" => "object", "properties" => { "query" => { "type" => "object" } } })
    block(1)
    @workflow = create(:workflow, scope: @project, name: "Weekly")
    @step = @workflow.steps.create!(name: "List", position: 1, kind: "action",
                                    kind_config: { "target" => "rest_operation", "api_operation_id" => @list.id, "effect" => "read",
                                                   "block" => "acme/items@1", "arguments" => { "query" => {} } })
    Versions.ensure_baseline!(@workflow)
  end

  def block(version, properties: { "query" => { "type" => "object" } })
    manifest = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "items", "version" => version, "label" => "Items",
                 "executor" => "action", "ports" => { "in" => {}, "out" => { "items" => "aixle/string@1" } },
                 "config" => { "type" => "object", "properties" => properties },
                 "uses" => { "transport" => "rest", "connection" => "Px", "operation" => "list_items" } }
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "items", version: version, manifest: manifest)
  end

  def move(to_ref, base_version: @workflow.reload.current_version_number)
    post api_v1_project_workflow_step_upgrades_path(@project, @workflow),
         params: { step_ids: [ @step.id ], to_ref: to_ref, base_version: base_version }, as: :json
  end

  test "moving a step answers the saved workflow, a misfit answers its refusals, and a stale version 409" do
    block(2)
    block(3, properties: {})
    sign_in_as(@owner)

    move("acme/items@3")
    assert_response :unprocessable_content
    assert_match(/query is not one of its settings/, response.parsed_body["refusals"].join)

    move("acme/items@2", base_version: 0)
    assert_response :conflict

    move("acme/items@2")
    assert_response :success
    assert_equal "acme/items@2", @step.reload.kind_config["block"]
    assert_equal @workflow.reload.current_version_number, response.parsed_body["currentVersionNumber"]
  end

  test "a viewer can't move steps" do
    viewer = create(:user, :onboarding_completed, company: @company, membership_role: :viewer, password: AuthHelper::TEST_PASSWORD)
    @project.add_collaborator(viewer)
    block(2)
    sign_in_as(viewer)

    move("acme/items@2")

    assert_response :forbidden
    assert_equal "acme/items@1", @step.reload.kind_config["block"]
  end
end
