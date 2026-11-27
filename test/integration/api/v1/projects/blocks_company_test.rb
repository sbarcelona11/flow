# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::BlocksCompanyTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  setup do
    build_composite_project
    sign_in_as(@user)
  end

  def list
    with_feature(:workflow_action_steps, true, company: @company) { get api_v1_project_blocks_path(@project), as: :json }
    response.parsed_body.index_by { |block| block["key"] }
  end

  test "company lists company blocks with source, package, state and ports" do
    company_package("crm", version: 1)
    with_feature(:workflow_action_steps, true, company: @company) { get company_api_v1_project_blocks_path(@project), as: :json }
    assert_response :success
    block = response.parsed_body["blocks"].sole
    assert_equal [ "company", "available", true, 0 ], block.values_at("source", "state", "available", "usedBy")
    assert_equal "#{@company.slug}/crm@1", block["package"]["ref"]
    assert_equal({ "in" => {}, "out" => { "items" => "aixle/string@1" } }, block["ports"])
    assert_equal false, response.parsed_body["truncated"] # rubocop:disable Minitest/RefuteFalse
  end

  test "index lists built-ins under aixle and an installed block once, under the project, with its package" do
    install = install!(company_package("crm", version: 1))
    create(:module_definition, scope: @project, kind: "block", namespace: @company.slug, slug: "grouped", version: 1, template_install: install,
                               manifest: Modules::BuiltinBlocks.find("aixle/wait-then-continue@1").to_h.merge("namespace" => @company.slug, "slug" => "grouped"))
    blocks = list
    assert_equal [ "aixle", 1, true ], blocks.fetch("aixle/draft-with-agent@1").values_at("source", "version", "available")
    installed = blocks.fetch("#{@company.slug}/grouped@1")
    assert_equal [ "project", { "ref" => "#{@company.slug}/crm@1", "trust" => "company" } ], installed.values_at("source", "fromPackage")
  end

  test "one broken shipped block does not take the listing down" do
    broken = Modules::BuiltinBlocks::Loaded.new(blocks: Modules::BuiltinBlocks.all.first(1),
                                                broken: [ Modules::BuiltinBlocks::Broken.new(file: "bad.json", message: "nope") ])
    Modules::BuiltinBlocks.stub(:loadable, broken) do
      blocks = list
      assert_response :success
      assert_equal 1, blocks.keys.grep(%r{\Aaixle/}).size
    end
  end

  test "built-in blocks have no diff" do
    with_feature(:workflow_action_steps, true, company: @company) do
      get diff_api_v1_project_blocks_path(@project), params: { from: "aixle/draft-with-agent@1", to: "aixle/draft-with-agent@1" }, as: :json
    end
    assert_response :unprocessable_content
    assert_equal "Built-in blocks have no diff.", response.parsed_body["error"]
  end

  test "without the workflow_action_steps flag nothing is listed and nothing expands" do
    with_feature(:workflow_action_steps, false, company: @company) do
      get api_v1_project_blocks_path(@project), as: :json
      assert_response :not_found
      get company_api_v1_project_blocks_path(@project), as: :json
      assert_response :not_found
      post expand_api_v1_project_blocks_path(@project), params: { ref: "aixle/draft-with-agent@1" }, as: :json
      assert_response :not_found
    end
  end
end
