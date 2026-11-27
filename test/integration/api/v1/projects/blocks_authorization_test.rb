# frozen_string_literal: true

require "test_helper"

# Policy (Api::V1::Projects::BlocksPolicy): diff => project_accessible?, index => project_accessible?, company => project_accessible?, aixle => project_accessible?.
class Api::V1::Projects::BlocksAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup { setup_project_authz_personas }

  teardown { teardown_authz }

  test "index is a project read" do
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_read(transport: :api) { get api_v1_project_blocks_path(@project), as: :json }
    end
  end

  test "company is a project read" do
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_read(transport: :api) { get company_api_v1_project_blocks_path(@project), as: :json }
    end
  end

  test "aixle is a project read" do
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_read(transport: :api) { get aixle_api_v1_project_blocks_path(@project), as: :json }
    end
  end

  test "diff is a project read" do
    [ 1, 2 ].each do |version|
      create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "items", version: version,
                                 manifest: { "kind" => "block", "namespace" => "acme", "slug" => "items", "version" => version, "label" => "Items",
                                             "executor" => "action", "ports" => { "in" => {}, "out" => {} },
                                             "uses" => { "transport" => "rest", "connection" => "Px", "operation" => "list_items" } })
    end
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_read(transport: :api) do
        get diff_api_v1_project_blocks_path(@project), params: { from: "acme/items@1", to: "acme/items@2" }, as: :json
      end
    end
  end

  test "expand is a project write" do
    with_feature(:workflow_action_steps, true, company: @company) do
      assert_project_write(transport: :api, allowed: :not_found) do
        post expand_api_v1_project_blocks_path(@project), params: { ref: "local/ghost@1" }, as: :json
      end
    end
  end
end
