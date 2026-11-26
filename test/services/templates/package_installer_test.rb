# frozen_string_literal: true

require "test_helper"

# Installing packages that bring REST connectors and modules, with their dependencies (P6 Task 4).
class Templates::PackageInstallerTest < ActiveSupport::TestCase
  include CompositeHelper

  TEMPLATES = Rails.root.join("test/fixtures/files/templates")

  setup do
    @user = create(:user, :employee, :onboarding_completed)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    enable_company_feature(:workflow_action_steps, @company)
    resolve_hosts_publicly!
    @api = Templates::Package.from_directory(TEMPLATES.join("acme-api"))
    @report = Templates::Package.from_directory(TEMPLATES.join("acme-report"))
    @api_version = record_version(@api)
  end

  def catalog(package)
    existing = CatalogTemplate.find_by(namespace: package.namespace, slug: package.slug)
    return existing if existing

    record_version(package) unless PackageVersion.public_catalog.exists?(namespace: package.namespace, slug: package.slug, version: package.version)
    CatalogTemplate.new.assign_package(package, commit_sha: PackageVersion.public_catalog.find_by!(namespace: package.namespace, slug: package.slug,
                                                                                                    version: package.version).commit_sha).tap(&:save!)
  end

  def web_reviewer = Authoring::Review.web_reviewer(user_session: UserSession.start!(user: @user))

  def installer(source, key: "k1", project: @project, **options)
    options[:reviewer] = web_reviewer unless options.key?(:proposal) || options.key?(:reviewer)
    source_option = source.is_a?(PackageVersion) ? { package_version: source } : { catalog_template: source }
    Templates::Installer.new(**source_option, user: @user, target: { project: project }, idempotency_key: key, **options)
  end

  def install_report(**options) = installer(catalog(@report), **options).apply

  test "a workflow package installs its dependency first, every row proposed and tied to its own install" do
    result = install_report

    root = result.install
    dependency = @project.template_installs.find_by!(slug: "acme-api")
    assert_equal [ root, root.package_version ], [ dependency.required_by, PackageVersion.find_by!(slug: "acme-report") ]
    assert_equal @api_version, dependency.package_version

    connector = ApiConnector.for_project(@project).sole
    operations = connector.api_operations.order(:id)
    modules = ModuleDefinition.for_project(@project).order(:id)
    rows = [ connector, *operations, *modules ]
    assert_equal [ "package" ], rows.map(&:origin).uniq
    assert_equal [ false ], rows.map(&:enabled).uniq
    assert_equal [ nil ], rows.map(&:reviewed_at).uniq
    assert_equal [ dependency.id ], rows.map(&:template_install_id).uniq
    assert_equal [ "acme", %w[list_clients create_invoice render_image], %w[type block] ], [ connector.package_key, operations.map(&:name), modules.map(&:kind) ]
    assert_equal({ "ApiConnector" => 1, "ApiOperation" => 3, "ModuleDefinition" => 2 },
                 Audit.where(action: "authoring.proposed").group(:auditable_type).count)
    block = modules.find_by!(kind: "block")
    assert_equal [ [ "ApiConnector", connector.id ], @api.sha256("modules/block/list-clients@1.json") ], [ block.connection_binding, block.source_digest ]
    assert_equal rows, result.created_records
    assert_equal %w[acme/acme-api@1 acme/acme-report@1], Audit.where(action: "package.installed").order(:id).map { |audit| audit.audited_changes["ref"] }
    assert_equal [ 1, 1 ], [ @api_version.reload.install_count, root.package_version.reload.install_count ]
  end

  test "an installed connector keeps its rate limit" do
    install_report

    assert_equal({ "requests" => 30, "per_seconds" => 60, "concurrency" => 2 }, ApiConnector.for_project(@project).sole.rate_limit)
  end

  test "an installed oauth2 connector has no credential, and no request reached the token host" do
    api = api_package("crm", host: "api.crm.example.com", connector: "Crm")
    api.definition["api_connectors"].first.merge!(
      "auth_type" => "oauth2",
      "auth_config" => { "flow" => "authorization_code", "token_url" => "https://auth.crm.example.com/token",
                         "authorization_url" => "https://login.crm.example.com/authorize", "scopes" => %w[contacts.read],
                         "client_id_item" => "CRM_CLIENT_ID", "client_secret_item" => "CRM_CLIENT_SECRET" }
    )
    api.definition["requires"]["secrets"] = [ { "name" => "CRM_CLIENT_ID" }, { "name" => "CRM_CLIENT_SECRET" } ]

    installer(record_version(api), secret_bindings: { "CRM_CLIENT_ID" => { "value" => "id-1" }, "CRM_CLIENT_SECRET" => { "value" => "secret-1" } }).apply

    connector = ApiConnector.for_project(@project).sole
    assert_equal "oauth2", connector.auth_type
    assert_empty OauthCredential.for_api_connector(connector)
    assert_not_requested :any, /auth\.crm\.example\.com/
  end

  test "an installed async operation keeps its section, disabled and unreviewed" do
    install_report

    operation = ApiConnector.for_project(@project).sole.api_operations.find_by!(name: "render_image")
    shipped = @api.api_connectors.sole["operations"].find { |entry| entry["name"] == "render_image" }["async"]
    assert_equal shipped, operation.async_config
    assert_predicate operation, :async?
    assert_equal [ "files.acme-cdn.com" ], operation.result_hosts
    assert_not operation.enabled
    assert_nil operation.reviewed_at
  end

  test "the installed workflow targets the new operation and block, and can't run until they are approved" do
    install_report

    step = @project.workflows.sole.steps.sole
    operation = ApiOperation.find_by!(name: "list_clients")
    assert_equal({ "target" => "rest_operation", "api_operation_id" => operation.id, "block" => "acme/list-clients@1", "effect" => "read",
                   "output_name" => "clients.json", "arguments" => { "query" => { "limit" => 50 } } }, step.kind_config)
    codes = DataFlow::Check.for_workflow(step.workflow, project: @project).errors.map(&:code)
    assert_equal [ "target_awaiting_review" ], codes
  end

  test "a dependency already installed with the same digest is reused, and another version is a planner error" do
    install_report
    second = installer(catalog(@report), key: "k2").apply

    assert_equal 1, ApiConnector.for_project(@project).count
    assert_equal 2, ModuleDefinition.for_project(@project).count
    assert_nil @project.template_installs.where(required_by: second.install).first
    assert_equal 2, @project.workflows.count

    newer_api = api_package("acme-api", version: 2)
    record_version(newer_api)
    newer = api_package("acme-report", version: 2, requires: [ [ newer_api ] ])
    error = assert_raises(Templates::Planner::NotInstallable) { installer(record_version(newer), key: "k3").plan }
    assert_match "acme/acme-api is installed at version 1 in this project; upgrade it to version 2 first", error.message
  end

  test "a company package installs only into its own company" do
    other = create(:project, :standalone)
    version = record_version(api_package("ledger", namespace: other.company.slug), company: other.company)

    error = assert_raises(Templates::Planner::NotInstallable) { installer(version).plan }
    assert_equal "This package was not found", error.message

    own = record_version(api_package("ledger", namespace: @company.slug), company: @company)
    installer(own).apply
    assert_equal "Ledger API", ApiConnector.for_project(@project).sole.name
  end

  test "an existing secret of the same name is never adopted unless it is bound" do
    existing = @project.config_items.create!(name: "ACME_TOKEN", item_type: "secret", value: "kept")

    result = install_report

    connector = ApiConnector.for_project(@project).sole
    assert_equal({ "config_item_name" => "ACME_TOKEN_2" }, connector.auth_config)
    item = result.install.setup_items.find_by!(kind: "secret")
    assert_equal [ "ACME_TOKEN_2", true ], item.detail.values_at("name", "connector")
    Templates::SetupChecklist.new(result.install, user: @user).refresh!
    @project.config_items.create!(name: "ACME_TOKEN_2", item_type: "secret", value: "later")
    Templates::SetupChecklist.new(result.install, user: @user).refresh!
    assert_equal "pending", item.reload.status
    assert_equal "kept", existing.reload.decrypted_value
  end

  test "a secret bound to an existing item, or to a typed value, is used as bound" do
    existing = @project.config_items.create!(name: "BILLING_KEY", item_type: "secret", value: "kept")
    install_report(secret_bindings: { "ACME_TOKEN" => { "config_item_id" => existing.id } })
    assert_equal({ "config_item_name" => "BILLING_KEY" }, ApiConnector.for_project(@project).sole.auth_config)

    project = create(:project, company: @company, owner: @user)
    project.config_items.create!(name: "ACME_TOKEN", item_type: "secret", value: "theirs")
    installer(catalog(@report), key: "k2", project: project, secret_bindings: { "ACME_TOKEN" => { "value" => "typed" } }).apply
    created = project.config_items.find_by!(name: "ACME_TOKEN_2")
    assert_equal [ "typed", { "config_item_name" => "ACME_TOKEN_2" } ], [ created.decrypted_value, ApiConnector.for_project(project).sole.auth_config ]
  end

  test "a secret can't be bound to another project's item, and a tool can't bind an existing one" do
    foreign = create(:project, :standalone).config_items.create!(name: "ACME_TOKEN", item_type: "secret", value: "x")
    error = assert_raises(Templates::Planner::InvalidInputs) { installer(catalog(@report), secret_bindings: { "ACME_TOKEN" => { "config_item_id" => foreign.id } }).plan }
    assert_equal "ACME_TOKEN can only be bound to a Config Item of this project", error.message

    own = @project.config_items.create!(name: "OTHER", item_type: "secret", value: "x")
    proposal = { user: @user, origin: "mcp", session: nil }
    assert_raises(Templates::Planner::NotAllowed) do
      installer(catalog(@report), proposal: proposal, secret_bindings: { "ACME_TOKEN" => { "config_item_id" => own.id } }).apply
    end
    assert_empty ApiConnector.for_project(@project)
  end

  test "a connector whose name is taken installs as a copy, and its blocks are rewritten and bound to it" do
    taken = create(:api_connector, scope: @project, name: "Acme", base_url: "https://other.example.com")

    plan = installer(catalog(@report)).plan
    assert_equal [ "conflict" ], plan.items.select { |item| item.section == "api_connectors" }.map(&:action)
    assert_raises(Templates::Installer::UnresolvedConflicts) { installer(catalog(@report)).apply }

    installer(catalog(@report), resolutions: { "api_connectors.acme/acme-api.acme" => "copy" }).apply

    copy = ApiConnector.for_project(@project).where.not(id: taken.id).sole
    block = ModuleDefinition.for_project(@project).find_by!(kind: "block")
    assert_equal "Acme (acme)", copy.name
    assert_equal [ "Acme (acme)", [ "ApiConnector", copy.id ] ], [ block.manifest.dig("uses", "connection"), block.connection_binding ]
  end

  test "the plan digest covers the permissions, and an install against an old digest is refused" do
    before = installer(catalog(@report)).plan
    bound = installer(catalog(@report), secret_bindings: { "ACME_TOKEN" => { "value" => "typed" } }).plan

    assert_not_equal before.permissions.digest, bound.permissions.digest
    assert_not_equal before.digest, bound.digest
    assert_raises(Templates::Installer::PlanChanged) do
      installer(catalog(@report), secret_bindings: { "ACME_TOKEN" => { "value" => "typed" } }, confirmed_digest: before.digest).apply
    end
    assert_empty ApiConnector.for_project(@project)
  end

  test "a dependency revoked or tampered with after the plan is refused at apply" do
    template = catalog(@report)
    digest = installer(template).plan.digest
    @api_version.revoke!(kind: "revoked", reason: "malware", by: nil)

    error = assert_raises(Templates::Planner::NotInstallable) { installer(template, confirmed_digest: digest).apply }
    assert_match "acme/acme-api@1 was revoked by its publisher: malware", error.message

    @api_version.update_columns(revoked_at: nil, revocation_kind: nil, revocation_reason: nil)
    @api_version.update_columns(definition: @api.definition.merge("name" => "Something else"))
    error = assert_raises(Templates::Planner::NotInstallable) { installer(template, confirmed_digest: digest).apply }
    assert_match "acme/acme-api@1 does not match its recorded digest", error.message
    assert_empty ApiConnector.for_project(@project)
  end

  test "a company without action steps can't install packages that bring connectors" do
    FeatureFlag.find_by!(key: "workflow_action_steps").overrides.find_by!(company: @company).update!(enabled: false)
    Current.feature_snapshot = nil

    error = assert_raises(Templates::Planner::NotAllowed) { installer(catalog(@report)).plan }
    assert_match "action steps", error.message
  end

  test "a host that resolves to a private address is refused at install, and nothing is created" do
    UrlSafetyValidator.stubs(:resolved_addresses).returns([ IPAddr.new("10.0.0.5") ])

    error = assert_raises(Templates::Planner::NotInstallable) { install_report }
    assert_match "Acme base_url", error.message
    assert_empty ApiConnector.for_project(@project)
    assert_empty TemplateInstall.where(project: @project)
  end

  test "a module already in the project with other content is a plan error" do
    create(:module_definition, scope: @project, namespace: "acme", slug: "client", kind: "type")

    plan = installer(catalog(@report)).plan
    assert_equal [ "acme/client@1 is already in this project with other content; a module version can't be replaced" ], plan.errors
    assert_raises(Templates::Planner::NotInstallable) { installer(catalog(@report)).apply }
  end

  test "an api package installs on its own, through the tool, without approving anything" do
    proposal = { user: @user, origin: "mcp", session: nil }

    result = installer(catalog(@api), proposal: proposal).apply

    assert_equal [ false, nil ], ApiConnector.for_project(@project).sole.then { |connector| [ connector.enabled, connector.reviewed_at ] }
    assert_nil result.install.required_by
    assert_equal 0, Audit.where(action: "authoring.approved").count
  end

  test "a block naming a dependency's connector follows that connector's installed name and is bound to it" do
    create(:api_connector, scope: @project, name: "Ledger API")
    ledger = api_package("ledger")
    record_version(ledger)
    root = record_version(api_package("books", requires: [ [ ledger ] ],
                                               modules: { "modules/block/entries@1.json" => block_manifest("acme", "entries", connection: "Ledger API", operation: "list_items") }))

    installer(root, resolutions: { "api_connectors.acme/ledger.ledger" => "copy" }).apply

    copy = ApiConnector.for_project(@project).find_by!(name: "Ledger API (acme)")
    block = ModuleDefinition.for_project(@project).find_by!(slug: "entries")
    assert_equal [ "Ledger API (acme)", [ "ApiConnector", copy.id ] ], [ block.manifest.dig("uses", "connection"), block.connection_binding ]
    assert_equal @project.template_installs.find_by!(slug: "books"), block.template_install
  end

  test "a block naming a connector no dependency has is a plan error" do
    ledger = api_package("ledger")
    record_version(ledger)
    root = record_version(api_package("books", requires: [ [ ledger ] ],
                                               modules: { "modules/block/entries@1.json" => block_manifest("acme", "entries", connection: "Elsewhere", operation: "list_items") }))

    assert_equal [ "acme/entries@1 uses \"Elsewhere\", which none of its packages has" ], installer(root).plan.errors
  end

  test "installing the same package again reuses its connectors and modules" do
    first = installer(catalog(@api)).apply
    second = installer(catalog(@api), key: "k2").apply

    assert_equal 1, ApiConnector.for_project(@project).count
    assert_equal 2, ModuleDefinition.for_project(@project).count
    assert_empty second.created_records
    assert_equal [ first.install, second.install ], TemplateInstall.where(project: @project).order(:id).to_a
    assert_equal [ second.install, false ], installer(catalog(@api), key: "k2").apply.then { |again| [ again.install, again.created ] }
  end

  test "a packaged composite names the package's operation by key and is installed naming its id" do
    composite = { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => "fetch-items", "version" => 1, "label" => "Fetch items",
                  "executor" => "composite", "ports" => { "in" => {}, "out" => { "items" => { "step" => "fetch", "output" => "items.json" } } },
                  "graph" => { "steps" => [ { "key" => "fetch", "kind" => "action", "name" => "Fetch",
                                              "kind_config" => { "target" => "rest_operation", "api_connector" => "billing", "api_operation" => "list_items",
                                                                 "effect" => "read", "output_name" => "items.json" } } ] } }
    version = record_version(api_package("billing", modules: { "modules/block/fetch-items@1.json" => composite }))

    installer(version).apply

    operation = ApiOperation.find_by!(name: "list_items")
    installed = ModuleDefinition.for_project(@project).find_by!(slug: "fetch-items")
    assert_equal({ "target" => "rest_operation", "api_operation_id" => operation.id, "effect" => "read", "output_name" => "items.json" },
                 installed.manifest.dig("graph", "steps", 0, "kind_config"))
    assert_equal version.to_package.sha256("modules/block/fetch-items@1.json"), installed.source_digest
  end

  test "a packaged composite that links a project file is refused, and one that links an output installs" do
    composite = lambda do |slug, token|
      config = { "target" => "rest_operation", "api_connector" => "billing", "api_operation" => "list_items", "effect" => "read" }
      { "kind" => "block", "format_version" => 1, "namespace" => "acme", "slug" => slug, "version" => 1, "label" => slug,
        "executor" => "composite", "ports" => { "in" => {}, "out" => {} },
        "graph" => { "steps" => [ { "key" => "fetch", "kind" => "action", "name" => "Fetch", "kind_config" => config.merge("output_name" => "items.json") },
                                  { "key" => "post", "kind" => "action", "name" => "Post", "depends_on" => [ "fetch" ],
                                    "kind_config" => config.merge("arguments" => { "u" => { "$link" => token } }) } ] } }
    end

    refused = record_version(api_package("billing", modules: { "modules/block/bad@1.json" => composite.call("bad", "{{asset:logo}}") }))
    assert_no_difference("ModuleDefinition.count") do
      assert_raises(Templates::Planner::NotInstallable) { installer(refused).apply }
    end

    allowed = record_version(api_package("billing", version: 2, modules: { "modules/block/good@1.json" => composite.call("good", "{{output:fetch:items.json}}") }))
    installer(allowed, key: "k-good").apply
    assert_equal "{{output:fetch:items.json}}",
                 ModuleDefinition.for_project(@project).find_by!(slug: "good").manifest.dig("graph", "steps", 1, "kind_config", "arguments", "u", "$link")
  end
end
