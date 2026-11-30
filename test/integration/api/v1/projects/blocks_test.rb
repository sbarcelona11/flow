# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::BlocksTest < ActionDispatch::IntegrationTest
  SCHEMA = { "type" => "object", "properties" => { "query" => { "type" => "string" } } }.freeze

  setup do
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @server = create(:mcp_server, :with_tool_schemas, scope: @project, name: "Billing", snapshot_tools: [
      { "name" => "search", "description" => "Find", "input_schema" => SCHEMA, "annotations" => { "readOnlyHint" => true } }
    ])
    sign_in_as(@owner)
  end

  def define_block(slug, project: @project, config: nil, **fields)
    manifest = { "kind" => "block", "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug.titleize,
                 "description" => "Does <b>things</b>", "executor" => "action",
                 "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "search" },
                 "ports" => { "in" => {}, "out" => { "hit_list" => "aixle/string@1" } }, "effect" => "write" }
    manifest["config"] = config if config
    create(:module_definition, scope: project, kind: "block", namespace: "acme", slug: slug, manifest: manifest.merge(fields))
  end

  def list
    with_feature(:workflow_action_steps, true, company: @company) { get api_v1_project_blocks_path(@project), as: :json }
    response.parsed_body.index_by { |block| block["key"] }
  end

  test "lists blocks with their status, target and effective effect" do
    define_block("lookup", config: { "type" => "object", "properties" => { "query" => { "type" => "string" } } })
    define_block("broken", config: { "type" => "object", "properties" => { "colour_name" => { "type" => "string" } } })

    blocks = list

    assert_response :success
    lookup = blocks.fetch("acme/lookup@1")
    assert_equal [ "valid", nil, "action", "write", "Does <b>things</b>" ],
                 lookup.values_at("status", "reason", "executor", "effect", "description")
    assert_equal({ "in" => {}, "out" => { "hit_list" => "aixle/string@1" } }, lookup["ports"])
    assert_equal({ "type" => "object", "properties" => { "query" => { "type" => "string" } } }, lookup["config"])
    assert_equal({ "type" => "mcp_tool", "connection" => "Billing", "operation" => "search", "name" => "search",
                   "mcpServerId" => @server.id, "tool" => "search", "toolId" => nil, "apiOperationId" => nil }, lookup["target"])
    broken = blocks.fetch("acme/broken@1")
    assert_equal "invalid", broken["status"]
    assert_equal "config property colour_name is not an argument of search", broken["reason"]
    assert_nil broken["target"]
    assert_nil broken["effect"]
    assert_equal({ "colour_name" => { "type" => "string" } }, broken["config"]["properties"])
  end

  test "another project's blocks are not listed" do
    other = create(:project, company: @company, owner: @owner)
    define_block("theirs", project: other)

    assert_empty list
  end

  test "404 when workflow_action_steps is off" do
    get api_v1_project_blocks_path(@project), as: :json

    assert_response :not_found
  end

  test "lists each block's origin and review state" do
    define_block("lookup")

    blocks = list

    assert_equal [ "web", "reviewed" ], blocks.fetch("acme/lookup@1").values_at("origin", "reviewState")
  end

  test "a block with no definition row reports no origin instead of claiming it was reviewed" do
    entry = Modules::Registry::Entry.new(kind: "block", key: "acme/ghost@1", manifest: nil, builtin: false, status: "invalid", reason: "x")

    json = ModuleBlockResource.new(entry, params: { definitions: {} }).to_h

    assert_nil json[:origin]
    assert_nil json[:reviewState]
  end

  def diff(from, to)
    with_feature(:workflow_action_steps, true, company: @company) { get diff_api_v1_project_blocks_path(@project), params: { from: from, to: to }, as: :json }
  end

  test "diff answers what changes between two versions of a block" do
    define_block("lookup", config: { "type" => "object", "properties" => { "query" => { "type" => "string" } } })
    create(:module_definition, scope: @project, kind: "block", namespace: "acme", slug: "lookup", version: 2, manifest: {
             "kind" => "block", "namespace" => "acme", "slug" => "lookup", "version" => 2, "label" => "Lookup", "executor" => "action",
             "uses" => { "transport" => "mcp", "connection" => "Billing", "operation" => "search" },
             "ports" => { "in" => {}, "out" => { "matches" => "aixle/string@1" } }, "effect" => "write"
           })

    diff("acme/lookup@1", "acme/lookup@2")

    assert_response :success
    assert response.parsed_body["breaking"]
    assert_includes response.parsed_body["changes"].map { |change| [ change["kind"], change["name"] ] },
                    [ "out_removed", "hit_list" ]
    assert_includes response.parsed_body["changes"].map { |change| [ change["kind"], change["name"] ] },
                    [ "setting_removed", "query" ]
  end

  test "diff 404s for a block that is not in this project" do
    define_block("lookup")

    diff("acme/lookup@1", "acme/ghost@1")

    assert_response :not_found
  end

  test "a block over an image operation lists its output file and a file port" do
    connector = create(:api_connector, scope: @project, name: "Gemini")
    create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                           response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png] } ])
    define_block("make-image", "uses" => { "transport" => "rest", "connection" => "Gemini", "operation" => "generate_image" },
                               "ports" => { "in" => {}, "out" => { "image" => "aixle/string@1" } })
    define_block("lookup")

    blocks = list

    assert_equal [ "image.png", { "in" => {}, "out" => { "image" => "aixle/file@1" } } ], blocks.fetch("acme/make-image@1").values_at("outputFile", "ports")
    assert_equal "hit_list.json", blocks.fetch("acme/lookup@1")["outputFile"]
  end

  test "only the first out port of a block over an image operation is the file" do
    connector = create(:api_connector, scope: @project, name: "Gemini")
    create(:api_operation, api_connector: connector, name: "generate_image", http_method: "POST", path: "/g", effect: "write",
                           response_files: [ { "data_path" => "a.*.b", "content_types" => %w[image/png] } ])
    define_block("make-image", "uses" => { "transport" => "rest", "connection" => "Gemini", "operation" => "generate_image" },
                               "ports" => { "in" => {}, "out" => { "image" => "aixle/string@1", "zmeta" => "aixle/record@1" } })

    blocks = list

    assert_equal({ "in" => {}, "out" => { "image" => "aixle/file@1", "zmeta" => "aixle/record@1" } }, blocks.fetch("acme/make-image@1")["ports"])
  end
end
