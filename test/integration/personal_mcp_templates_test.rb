# frozen_string_literal: true

require "test_helper"

class PersonalMCPTemplatesTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @token = @user.regenerate_mcp_token!
    create(:tool, :system, name: "board_add_comment")
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/dev-team-sdlc"))
    @template = CatalogTemplate.new.assign_package(package, commit_sha: "c" * 40).tap(&:save!)
  end

  def call_tool(name, args = {})
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: name, arguments: args } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }
    response.parsed_body
  end

  def payload(body) = JSON.parse(body.dig("result", "content").first["text"])
  def text(body) = body.dig("result", "content").map { |c| c["text"] }.join(" ")

  test "search and get describe the catalog without installing anything" do
    results = payload(call_tool("search_template_catalog", { query: "delivery" }))["results"]
    assert_equal [ "acme/dev-team-sdlc" ], results.pluck("identifier")
    assert_equal({ "integrations" => [ "github" ] }, results.first["requires"].slice("integrations"))

    detail = payload(call_tool("get_template", { template: "acme/dev-team-sdlc" }))
    assert_equal [ "Backlog", "Tech Design", "Code Review", "Done" ], detail["board_columns"]
    assert_equal %w[default_branch review_language], detail["inputs"].pluck("key")
    assert detail["runs_third_party_images"]
  end

  test "an approved first version of a partner source is searchable and readable" do
    CatalogSource.create!(namespace: "partner", repository: "partner-corp/flow-pack")
    version = record_version(api_package("billing", namespace: "partner")).tap { |row| row.update!(review_state: "held") }
    assert_empty payload(call_tool("search_template_catalog", { query: "billing" }))["results"]

    Templates::VersionReview.approve!(version, by: @user)

    assert_equal [ "partner/billing" ], payload(call_tool("search_template_catalog", { query: "billing" }))["results"].pluck("identifier")
    detail = payload(call_tool("get_template", { template: "partner/billing" }))
    assert_equal "partner/billing", detail["identifier"]
  end

  test "a dry run returns the plan and writes nothing" do
    assert_no_difference -> { Project.count } do
      body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id,
                                             idempotency_key: "a", dry_run: true })
      plan = payload(body)["plan"]
      assert_equal "new_project", plan["target"]
      assert plan["resolved"]
    end
  end

  test "install creates the project and never echoes the secret back" do
    body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id, idempotency_key: "b",
                                           version: @template.version, commit_sha: @template.commit_sha,
                                           secrets: { "SENTRY_TOKEN" => "tok-secret-value" } })

    result = payload(body)
    project = Project.find(result["project_id"])
    assert_equal @user, project.owner
    assert_match %r{/company/#{project.company.slug}/projects/#{project.id}/template_installs/#{result['template_install_id']}\z},
                 result["checklist_url"]
    assert_not_includes text(body), "tok-secret-value"
  end

  test "install through the tool proposes every server and probes none" do
    result = payload(call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id, idempotency_key: "p1" }))

    project = Project.find(result["project_id"])
    servers = project.mcp_servers.to_a
    assert_equal 2, servers.size
    servers.each { |server| assert_equal [ "mcp", false, false ], [ server.origin, server.enabled, server.reviewed? ] }
    approvals = result["checklist"].select { |item| item["kind"] == "review" }
    assert_equal servers.map { |server| "Approve the MCP server #{server.name}" }.sort, approvals.pluck("label").sort
    assert_not_requested :any, /.*/
  end

  test "export_template packages an installed project and refuses what it cannot carry" do
    project = Project.find(payload(call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id,
                                                                    idempotency_key: "e" }))["project_id"])

    body = call_tool("export_template", { project_id: project.id, namespace: "acme", slug: "my-delivery", name: "My delivery",
                                          include_assets: true })
    assert_not body.dig("result", "isError"), text(body)
    exported = payload(body)
    assert_equal "templates/acme/my-delivery", exported["directory"]
    assert_match(/slug: my-delivery/, exported["template_yaml"])
    assert_includes exported["files"].pluck("path"), "snapshots/skills/code_review.md"
    assert_equal({ "repository" => "AixleHQ/flow-templates", "branch" => "main", "directory" => "templates/acme/my-delivery" },
                 exported["publish"].slice("repository", "branch", "directory"))
    assert(exported["notes"].any? { |note| note.include?("README.md and SETUP.md") })

    project.mcp_servers.find_by!(name: "Sentry").update!(headers: { "X-Org" => "acme" })
    refused = call_tool("export_template", { project_id: project.id, namespace: "acme", slug: "my-delivery", name: "My delivery",
                                            include_assets: true })
    assert refused.dig("result", "isError")
    assert_match(/X-Org holds a literal value/, text(refused))
  end

  test "the publish-template skill names the repository and the validator" do
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: "resources/read",
                   params: { uri: "skill://publish-template/SKILL.md" } }.to_json,
         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}" }

    guide = response.parsed_body.dig("result", "contents", 0, "text")
    assert_match(%r{AixleHQ/flow-templates}, guide)
    assert_match(/bin\/validate/, guide)
  end

  def install_package_catalog
    project = create(:project, company: @company, owner: @user)
    flag = FeatureFlag.find_or_create_by!(key: "workflow_action_steps")
    flag.overrides.find_or_initialize_by(company: @company).update!(enabled: true, reason: "test")
    resolve_hosts_publicly!
    package = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/acme-api"))
    version = record_version(package)
    CatalogTemplate.new.assign_package(package, commit_sha: version.commit_sha).save!
    project
  end

  test "a package's dry run shows what it may do; the install leaves it waiting for review on the web" do
    project = install_package_catalog

    plan = payload(call_tool("install_template", { template: "acme/acme-api", project_id: project.id, idempotency_key: "d", dry_run: true }))["plan"]
    assert_equal [ "api.example.com", "files.acme-cdn.com" ], plan["permissions"]["hosts"].pluck("host")
    assert_equal [ [ "ACME_TOKEN", "api.example.com" ] ], plan["permissions"]["secrets"].map { |secret| secret.values_at("name", "host") }
    assert_equal %w[write write read], plan["permissions"]["operations"].pluck("effect")
    assert_equal [], plan["dependencies"]
    assert_match(/\A\h{64}\z/, plan["digest"])

    result = payload(call_tool("install_template", { template: "acme/acme-api", project_id: project.id, idempotency_key: "i", enable_now: true }))
    connector = ApiConnector.for_project(project).sole
    assert_equal [ false, nil, "package" ], [ connector.enabled, connector.reviewed_at, connector.origin ]
    assert_equal 0, Audit.where(action: "authoring.approved").count
    assert_match %r{/company/#{project.company.slug}/projects/#{project.id}/template_installs/#{result['template_install_id']}\z}, result["review_url"]
    assert_match(/waiting for review/, result["note"])
  end

  test "get_template describes a package's connectors, blocks, dependencies and trust" do
    install_package_catalog

    detail = payload(call_tool("get_template", { template: "acme/acme-api" }))

    assert_equal [ "community", [] ], detail.values_at("trust", "dependencies")
    assert_equal [ { "name" => "Acme", "host" => "api.example.com", "auth_type" => "bearer",
                     "operations" => [ { "label" => "GET /v1/clients", "effect" => "read", "cost_cents" => nil },
                                       { "label" => "POST /v1/clients/{client_id}/invoices", "effect" => "write", "cost_cents" => 2 },
                                       { "label" => "POST /v1/renders", "effect" => "write", "cost_cents" => nil } ] } ],
                 detail["contents"]["api_connectors"]
    assert_equal [ %w[acme/client@1 type], %w[acme/list-clients@1 block] ], detail["contents"]["modules"].map { |row| row.values_at("ref", "kind") }
    assert_equal({ "api_connectors" => 1, "modules" => 2 }, detail["includes"].slice("api_connectors", "modules"))
  end

  test "the tool can't send an existing secret to a package's host" do
    project = install_package_catalog
    item = project.config_items.create!(name: "BILLING_KEY", item_type: "secret", value: "s")

    body = call_tool("install_template", { template: "acme/acme-api", project_id: project.id, idempotency_key: "s",
                                           secret_bindings: { "ACME_TOKEN" => { "config_item_id" => item.id } } })

    assert_match(/Only a person on the install page/, text(body))
    assert_empty ApiConnector.for_project(project)
  end

  test "a stale version is refused as a tool error" do
    body = call_tool("install_template", { template: "acme/dev-team-sdlc", company_id: @company.id, idempotency_key: "c",
                                           version: @template.version + 1 })

    assert body.dig("result", "isError")
    assert_match(/changed since you opened it/, text(body))
  end
end
