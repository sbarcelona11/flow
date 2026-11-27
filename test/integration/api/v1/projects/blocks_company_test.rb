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

  test "index lists an installed block once, under the project, with its package, and no built-ins" do
    install = install!(company_package("crm", version: 1))
    create(:module_definition, scope: @project, kind: "block", namespace: @company.slug, slug: "grouped", version: 1, template_install: install,
                               manifest: Modules::BuiltinBlocks.find("aixle/wait-then-continue@1").to_h.merge("namespace" => @company.slug, "slug" => "grouped"))
    blocks = list
    assert_equal [ "#{@company.slug}/grouped@1" ], blocks.keys
    assert_equal [ "project", { "ref" => "#{@company.slug}/crm@1", "trust" => "company" } ], blocks.values.sole.values_at("source", "fromPackage")
  end

  def aixle
    with_feature(:workflow_action_steps, true, company: @company) { get aixle_api_v1_project_blocks_path(@project), as: :json }
    response.parsed_body["blocks"]
  end

  test "aixle lists the four built-in blocks" do
    blocks = aixle.index_by { |block| block["key"] }
    assert_equal 24, blocks.size
    draft = blocks.fetch("aixle/draft-with-agent@1")
    assert_equal [ "aixle", 1, true, nil, "composite" ], draft.values_at("source", "version", "available", "unavailableReason", "executor")
    assert_equal({ "in" => { "brief" => "aixle/string@1" }, "out" => { "draft" => "aixle/file@1" } }, draft["ports"])
  end

  test "aixle lists every shipped built-in block, available, with its area in the description" do
    blocks = aixle.index_by { |block| block["key"] }
    assert_equal Modules::BuiltinBlocks.all.map(&:key).sort, blocks.keys.sort
    assert_equal 24, blocks.size
    assert(blocks.values.all? { |block| block["available"] && block["source"] == "aixle" })
    email = blocks.fetch("aixle/follow-up-email@1")
    assert_equal "Follow-up email", email["label"]
    assert_match(/\ASales: /, email["description"])
    assert_equal({ "in" => { "notes" => "aixle/string@1", "next_step" => "aixle/string@1" }, "out" => { "email" => "aixle/file@1" } }, email["ports"])
  end

  test "one broken shipped block does not take the aixle listing down" do
    broken = Modules::BuiltinBlocks::Loaded.new(blocks: Modules::BuiltinBlocks.all.first(1),
                                                broken: [ Modules::BuiltinBlocks::Broken.new(file: "bad.json", message: "nope") ])
    log = StringIO.new
    previous = Rails.logger
    Rails.logger = Logger.new(log)
    begin
      Modules::BuiltinBlocks.stub(:loadable, broken) { assert_equal 1, aixle.size }
    ensure
      Rails.logger = previous
    end
    assert_response :success
    assert_includes log.string, "bad.json"
    refute_includes log.string, "nope"
  end

  test "company never shows another company's package, install or count" do
    version = company_package("crm", version: 1)
    other = create(:company)
    other_owner = create(:user, :admin, :onboarding_completed, company: other)
    other_project = create(:project, company: other, owner: other_owner)
    theirs = record_version(api_package("secret", namespace: other.slug, modules: { "modules/block/lookup@1.json" => block_manifest(other.slug, "lookup", connection: "Secret API", operation: "list_items") }), company: other)
    install!(theirs, project: other_project)
    TemplateInstall.create!(project: other_project, package_version: version, namespace: version.namespace, slug: version.slug, version: 1,
                            package_digest: version.package_digest, idempotency_key: SecureRandom.uuid, installed_by: other_owner)
    with_feature(:workflow_action_steps, true, company: @company) { get company_api_v1_project_blocks_path(@project), as: :json }
    block = response.parsed_body["blocks"].sole
    assert_equal [ "#{@company.slug}/crm@1", "available", 0 ], [ block["package"]["ref"], block["state"], block["usedBy"] ]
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
      get aixle_api_v1_project_blocks_path(@project), as: :json
      assert_response :not_found
      post expand_api_v1_project_blocks_path(@project), params: { ref: "aixle/draft-with-agent@1" }, as: :json
      assert_response :not_found
    end
  end
end
