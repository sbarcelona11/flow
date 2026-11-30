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

  test "the nodes API returns the connection the way the canvas reads it" do
    resolve_hosts_publicly!
    config = { "flow" => "authorization_code", "token_url" => "https://auth.example.com/token",
               "authorization_url" => "https://auth.example.com/authorize", "client_id_item" => "CRM_ID", "client_secret_item" => "CRM_SECRET" }
    connector = create(:api_connector, scope: @project, name: "CRM", auth_type: "oauth2", auth_config: config)
    create(:config_item, name: "CRM_ID", value: "cid", scope: @project)
    create(:config_item, :secret, name: "CRM_SECRET", value: "secret-value", scope: @project)
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => "crm-read", "version" => 1, "label" => "CRM read", "executor" => "action",
                 "uses" => { "transport" => "rest", "connection" => "CRM", "operation" => "list" }, "ports" => { "in" => {}, "out" => {} } }
    parsed = Modules::Manifest.from_hash(manifest)
    entry = Modules::Registry::Entry.new(kind: "block", key: parsed.key, manifest: parsed, builtin: false, status: "valid",
                                         reason: nil, operation: Struct.new(:base_effect, :key).new("read", "list"))
    Modules::Registry.stubs(:new).returns(stub(blocks: [ entry ]))

    with_feature(:workflow_action_steps, true, company: @company) { get api_v1_project_nodes_path(@project), as: :json }

    nodes = response.parsed_body["nodes"].index_by { |node| node["id"] }
    assert_equal({ "connectorId" => connector.id, "connectorName" => "CRM", "state" => "needs_connection",
                   "connectPath" => "/oauth/api_connectors/#{connector.id}/connect" }, nodes.fetch("block:acme/crm-read@1")["connection"])
    assert_nil nodes.fetch("step:agent")["connection"]
    assert_not_includes response.body, "secret-value"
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
