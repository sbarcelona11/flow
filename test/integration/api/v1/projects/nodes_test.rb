# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::NodesTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    sign_in_as(@owner)
  end

  test "lists the nodes of the project" do
    with_feature(:workflow_action_steps, true, company: @company) { get api_v1_project_nodes_path(@project), as: :json }

    assert_response :success
    nodes = response.parsed_body["nodes"].index_by { |node| node["id"] }
    assert nodes.key?("step:agent")
    assert_equal({ "result" => "aixle/record@1" }, nodes.fetch("action:transform")["outPorts"])
  end

  test "needs workflow_action_steps" do
    with_feature(:workflow_action_steps, false, company: @company) { get api_v1_project_nodes_path(@project), as: :json }

    assert_response :not_found
  end

  test "another company's project is not found" do
    other_company = create(:company)
    other = create(:project, company: other_company, owner: create(:user, :admin, company: other_company))
    with_feature(:workflow_action_steps, true, company: @company) { get api_v1_project_nodes_path(other), as: :json }

    assert_response :not_found
  end
end
