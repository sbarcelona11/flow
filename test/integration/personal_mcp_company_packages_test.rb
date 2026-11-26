# frozen_string_literal: true

require "test_helper"

# search_template_catalog and get_template over MCP: a company's private packages are the company's own (P6 Task 6, C9).
class PersonalMCPCompanyPackagesTest < ActionDispatch::IntegrationTest
  include CompositeHelper

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    enable_company_feature(:workflow_action_steps, @company)
    @token = @user.regenerate_mcp_token!
    @own = record_version(api_package("billing", namespace: @company.slug), company: @company, publisher: @user)
    @newer = record_version(api_package("billing", namespace: @company.slug, version: 2), company: @company, publisher: @user)

    @other_company = create(:company)
    enable_company_feature(:workflow_action_steps, @other_company)
    @secret = record_version(api_package("billing", namespace: @other_company.slug), company: @other_company)
    record_version(api_package("hidden-api", namespace: @other_company.slug), company: @other_company)
  end

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])

  test "search lists the newest installable version of the company's own packages and never another company's" do
    results = payload(call_tool("search_template_catalog", { source: "company" }))["results"]

    assert_equal [ "#{@company.slug}/billing" ], results.pluck("identifier")
    assert_equal [ 2, "company", "company" ], results.first.values_at("version", "source", "trust")
    assert_not_includes results.to_json, @other_company.slug
    assert_equal [], payload(call_tool("search_template_catalog", { query: "hidden" }))["results"]
  end

  test "a withdrawn newest version falls back to the one before, and a fully withdrawn package disappears" do
    @newer.revoke!(kind: "withdrawn", reason: "gone", by: @user)
    assert_equal [ 1 ], payload(call_tool("search_template_catalog", { source: "company" }))["results"].pluck("version")

    @own.revoke!(kind: "withdrawn", reason: "gone", by: @user)
    assert_equal [], payload(call_tool("search_template_catalog", { source: "company" }))["results"]
  end

  test "get reads the company's package with an install link, and another company's is not found" do
    detail = payload(call_tool("get_template", { template: "#{@company.slug}/billing" }))
    assert_equal [ 2, "company" ], detail.values_at("version", "trust")
    assert_match(%r{/company/#{@company.slug}/template_installs/new\?.*source=company}, detail["install_url"])

    assert_equal 1, payload(call_tool("get_template", { template: "#{@company.slug}/billing", version: 1 }))["version"]

    body = call_tool("get_template", { template: "#{@other_company.slug}/billing" })
    assert_match(/not in the catalog/, body.to_json)
    assert_not_includes body.to_json, @secret.package_digest
  end

  test "a public template with the same name as the company's package is ambiguous until the source is named" do
    CatalogTemplate.new.assign_package(Templates::Package.new(definition: {
      "format_version" => 1, "namespace" => @company.slug, "slug" => "billing", "version" => 7, "name" => "Shadow",
      "agents" => [ { "key" => "a", "name" => "a", "title" => "A", "persona" => "p" } ]
    }), commit_sha: SecureRandom.hex(20)).save!

    body = call_tool("get_template", { template: "#{@company.slug}/billing" })
    assert_match(/both the public catalog and your company's catalog.*source/, body.to_json)
    assert_not_includes body.to_json, "Shadow"

    assert_equal "company", payload(call_tool("get_template", { template: "#{@company.slug}/billing", source: "company" }))["trust"]
    assert_equal "Shadow", payload(call_tool("get_template", { template: "#{@company.slug}/billing", source: "public" }))["name"]
  end

  test "a company without the feature has no private catalog over MCP" do
    FeatureFlag.find_by!(key: "workflow_action_steps").overrides.where(company: @company).destroy_all
    Current.feature_snapshot = nil

    assert_equal [], payload(call_tool("search_template_catalog", { source: "company" }))["results"]
    assert_match(/not in the catalog/, call_tool("get_template", { template: "#{@company.slug}/billing" }).to_json)
  end

  test "no tool publishes to the company catalog" do
    names = PersonalTools.constants.map(&:to_s)

    assert_empty names.grep(/Publish/i)
  end
end
