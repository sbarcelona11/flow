# frozen_string_literal: true

require "test_helper"

class Templates::ExporterModulesTest < ActiveSupport::TestCase
  include CompositeHelper

  TOKEN_VALUE = "tok-live-value-9f3"

  setup do
    build_composite_project
    @secret = create(:config_item, scope: @project, name: "ACME_TOKEN", item_type: :variable, value: TOKEN_VALUE)
    @connector.update!(name: "Acme", auth_type: "bearer", auth_config: { "config_item_name" => "ACME_TOKEN" }, description: "The Acme API")
    @list = create(:api_operation, api_connector: @connector, name: "list_clients", path: "/clients")
    @type = create(:module_definition, scope: @project, kind: "type", namespace: "local", slug: "client", version: 1,
                                       manifest: module_manifest("type", "client", "schema" => { "type" => "object" }))
    @block = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "list-clients", version: 1,
                                        bound_connection: @connector, manifest: block_manifest)
  end

  def module_manifest(kind, slug, extra = {})
    { "kind" => kind, "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug.humanize }.merge(extra)
  end

  def block_manifest(operation: "list_clients", out: "list<local/client@1>")
    module_manifest("block", "list-clients", "executor" => "action", "effect" => "read",
                                             "ports" => { "in" => {}, "out" => { "clients" => out } },
                                             "uses" => { "transport" => "rest", "connection" => "Acme", "operation" => operation })
  end

  def export(**options)
    Templates::Exporter.new(project: @project, namespace: "acme", slug: "exported", name: "Exported", include_board: false,
                            workflow_ids: [], **options).call
  end

  def refusal(**options)
    assert_raises(Templates::Exporter::ExportError) { export(**options) }.errors.join("; ")
  end

  def module_json(result, path) = JSON.parse(result.package.file(path))

  def install_of(identifier = "partner/billing", version: 2, package_version: nil)
    namespace, slug = identifier.split("/")
    TemplateInstall.create!(project: @project, namespace: namespace, slug: slug, version: version, commit_sha: "a" * 40,
                            package_digest: "b" * 64, idempotency_key: SecureRandom.hex(4), package_version: package_version)
  end

  test "a connector, its operations, a block over one and the type the block names export as an api package" do
    result = export(api_connector_ids: [ @connector.id ], module_definition_ids: [ @block.id ])

    package = result.package
    assert_equal "api", package.kind
    connector = package.api_connectors.sole
    assert_equal [ "Acme", "https://api.example.com/v1", "bearer", { "config_item_name" => "ACME_TOKEN" } ],
                 connector.values_at("name", "base_url", "auth_type", "auth_config")
    assert_equal %w[get_invoice list_clients], connector["operations"].pluck("name")
    assert_equal [ { "name" => "ACME_TOKEN" } ], package.definition.dig("requires", "secrets").map { |s| s.slice("name") }
    assert_equal %w[acme/client@1 acme/list-clients@1], package.modules.pluck("ref")
    assert_equal({ "clients" => "list<acme/client@1>" }, module_json(result, "modules/block/list-clients@1.json").dig("ports", "out"))
    assert_equal "acme", module_json(result, "modules/type/client@1.json")["namespace"]
  end

  test "an async operation's section exports as it was installed" do
    shipped = Templates::Package.from_directory(Rails.root.join("test/fixtures/files/templates/acme-api"))
                                .api_connectors.sole["operations"].find { |entry| entry["name"] == "render_image" }["async"]
    create(:api_operation, api_connector: @connector, name: "render_image", http_method: "POST", effect: "write", path: "/renders", async_config: shipped)

    result = export(api_connector_ids: [ @connector.id ])

    exported = result.package.api_connectors.sole["operations"].find { |entry| entry["name"] == "render_image" }
    assert_equal shipped, exported["async"]
    assert_nil result.package.api_connectors.sole["operations"].find { |entry| entry["name"] == "list_clients" }["async"]
  end

  test "no value, id or token leaves with the package" do
    @connector.update_columns(default_headers: { "X-Client" => "aixle" })

    result = export(api_connector_ids: [ @connector.id ], module_definition_ids: [ @block.id ])

    everything = [ result.template_yaml, *result.package.files.values ].join("\n")
    assert_not_includes everything, TOKEN_VALUE
    assert_not_includes result.package.definition.to_s, "value"
    assert_no_match(/_id\b/, everything)
    assert_not_includes everything, @project.id.to_s + '"'
  end

  test "a workflow with a REST step and a block step names the connector by key and the block by its renamed ref" do
    workflow = create(:workflow, scope: @project, name: "Clients")
    rest = create(:step, workflow: workflow, name: "List", position: 1, kind: "action",
                         kind_config: rest_config("read", "output_name" => "clients.json").merge("api_operation_id" => @list.id))
    block = create(:step, workflow: workflow, name: "Block list", position: 2, kind: "action", depends_on_step_ids: [ rest.id ],
                          kind_config: rest_config("read", "output_name" => "clients.json", "block" => "local/list-clients@1")
                                         .merge("api_operation_id" => @list.id))

    result = export(workflow_ids: [ workflow.id ])

    steps = result.package.definition["workflows"].sole["steps"].index_by { |step| step["name"] }
    assert_equal({ "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "list_clients", "effect" => "read",
                   "output_name" => "clients.json", "arguments" => {} }, steps["List"]["kind_config"])
    assert_equal "acme/list-clients@1", steps["Block list"]["kind_config"]["block"]
    assert_equal "list_clients", steps["Block list"]["kind_config"]["api_operation"]
    assert_equal %w[workflow], [ result.package.kind ]
    assert_equal [ "acme" ], result.package.api_connectors.pluck("key")
    assert_equal %w[acme/client@1 acme/list-clients@1], result.package.modules.pluck("ref")
    assert_not_nil block
  end

  test "a module in another namespace is renamed with every reference to it" do
    other = create(:module_definition, scope: @project, kind: "type", namespace: "mine", slug: "invoice", version: 1,
                                       manifest: module_manifest("type", "invoice", "namespace" => "mine", "schema" => { "type" => "object" }))
    outputs = create(:module_definition, scope: @project, kind: "block", namespace: "mine", slug: "uses-both", version: 1, bound_connection: @connector,
                                         manifest: block_manifest(out: "list<local/client@1>").merge(
                                           "namespace" => "mine", "slug" => "uses-both",
                                           "ports" => { "in" => { "invoice" => "mine/invoice@1" }, "out" => { "clients" => "list<local/client@1>" } }
                                         ))

    result = export(module_definition_ids: [ outputs.id ])

    assert_equal %w[acme/client@1 acme/invoice@1 acme/uses-both@1], result.package.modules.pluck("ref")
    ports = module_json(result, "modules/block/uses-both@1.json")["ports"]
    assert_equal({ "in" => { "invoice" => "acme/invoice@1" }, "out" => { "clients" => "list<acme/client@1>" } }, ports)
    assert_not_includes result.package.files.values.join, "local/"
    assert_not_includes result.package.files.values.join, "mine/"
    assert_predicate other, :present?
  end

  test "two modules that would take the same ref are refused" do
    create(:module_definition, scope: @project, kind: "type", namespace: "mine", slug: "client", version: 1,
                               manifest: module_manifest("type", "client", "namespace" => "mine", "schema" => { "type" => "object" }))
    mine = ModuleDefinition.find_by!(namespace: "mine")

    assert_match(/would both become acme\/client@1/, refusal(module_definition_ids: [ @type.id, mine.id ]))
  end

  test "an installed connector becomes a required package, is not exported, and the step names its package" do
    install = install_of
    @connector.update_columns(template_install_id: install.id, package_key: "billing")
    workflow = create(:workflow, scope: @project, name: "Uses dependency")
    create(:step, workflow: workflow, name: "Fetch", position: 1, kind: "action", kind_config: rest_config("read", "output_name" => "i.json"))

    result = export(workflow_ids: [ workflow.id ])

    assert_empty result.package.api_connectors
    assert_equal [ { ref: "partner/billing@2", digest: "b" * 64, source: nil } ], result.package.dependencies
    assert_equal({ "target" => "rest_operation", "api_connector" => "billing", "package" => "partner/billing", "api_operation" => "get_invoice",
                   "effect" => "read", "output_name" => "i.json", "arguments" => {} },
                 result.package.definition["workflows"].sole["steps"].sole["kind_config"])
  end

  test "an installed block is required too, and a block of the package may use a dependency's connector" do
    install = install_of
    @connector.update_columns(template_install_id: install.id, package_key: "billing")
    @block.update_columns(template_install_id: install.id)
    mine = create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "mine", version: 1,
                                      manifest: module_manifest("block", "mine", "executor" => "action", "effect" => "read",
                                                                                 "ports" => { "in" => {}, "out" => { "clients" => "list<local/client@1>" } },
                                                                                 "uses" => { "transport" => "rest", "connection" => "Acme", "operation" => "list_clients" }))
    @type.update_columns(template_install_id: install.id)

    result = export(module_definition_ids: [ mine.id ])

    assert_equal %w[acme/mine@1], result.package.modules.pluck("ref")
    assert_equal [ "partner/billing@2" ], result.package.dependencies.pluck(:ref)
    assert_equal({ "clients" => "list<local/client@1>" }, module_json(result, "modules/block/mine@1.json").dig("ports", "out"))
  end

  test "a dependency from a company's private catalog needs a private package" do
    private_version = create(:package_version, :company, company: @company, namespace: "partner", slug: "billing", version: 2)
    install = install_of(package_version: private_version)
    @connector.update_columns(template_install_id: install.id, package_key: "billing")
    workflow = create(:workflow, scope: @project, name: "Private")
    create(:step, workflow: workflow, name: "Fetch", position: 1, kind: "action", kind_config: rest_config("read", "output_name" => "i.json"))

    assert_match(/comes from a company catalog/, refusal(workflow_ids: [ workflow.id ]))

    result = export(workflow_ids: [ workflow.id ], public_catalog: false)
    assert_equal "company", result.package.dependencies.sole[:source]
  end

  test "an uninstalled package can't be required" do
    install = install_of
    install.update!(uninstalled_at: Time.current)
    @connector.update_columns(template_install_id: install.id, package_key: "billing")

    assert_match(/partner\/billing, which was uninstalled/, refusal(api_connector_ids: [ @connector.id ]))
  end

  test "a connector waiting for review, a revoked module and a rejected one stop the export with a reason" do
    proposed = create(:api_connector, :proposed, scope: @project, name: "Draft")
    assert_match(/connector Draft is waiting for review; approve it before exporting/, refusal(api_connector_ids: [ proposed.id ]))

    @block.update_columns(enabled: false, package_revoked_at: Time.current)
    assert_match(/block local\/list-clients@1 was revoked by its publisher/, refusal(module_definition_ids: [ @block.id ]))

    @block.update_columns(package_revoked_at: nil, rejected_at: Time.current, reviewed_at: nil)
    assert_match(/was rejected/, refusal(module_definition_ids: [ @block.id ]))

    @block.update_columns(rejected_at: nil, reviewed_at: Time.current)
    assert_match(/is disabled; enable it before exporting/, refusal(module_definition_ids: [ @block.id ]))
  end

  test "an operation a step uses must be reviewed, and one nothing uses is left out with a note" do
    draft = create(:api_operation, :proposed, api_connector: @connector, name: "draft_call")
    draft_step_config = rest_config("read", "output_name" => "d.json").merge("api_operation_id" => @operation.id)

    result = export(api_connector_ids: [ @connector.id ])
    assert_not_includes result.package.api_connectors.sole["operations"].pluck("name"), "draft_call"
    assert(result.notes.any? { |note| note.include?("Acme draft_call is not available to export") })

    workflow = create(:workflow, scope: @project, name: "Uses draft")
    step = create(:step, workflow: workflow, name: "Draft", position: 1, kind: "action", kind_config: draft_step_config)
    step.update_columns(kind_config: draft_step_config.merge("api_operation_id" => draft.id))
    assert_match(/operation Acme draft_call is waiting for review/, refusal(workflow_ids: [ workflow.id ]))
  end

  test "a literal credential in a connector is refused by name, even when the model would not let it be saved" do
    @connector.update_columns(default_headers: { "X-Trace" => "sk-live_abcdefghijklmnopqrst" })
    assert_match(/api connector Acme.*credential/, refusal(api_connector_ids: [ @connector.id ]))

    @connector.update_columns(default_headers: { "X-Api-Key" => "plain" })
    assert_match(/looks like a credential/, refusal(api_connector_ids: [ @connector.id ]))

    @connector.update_columns(default_headers: {}, description: "Use token sk-live_abcdefghijklmnopqrst")
    assert_match(/credential/, refusal(api_connector_ids: [ @connector.id ]))
  end

  test "a connector at an internal address is refused by the validator the import uses" do
    @connector.update_columns(base_url: "https://10.0.0.5/v1")

    assert_match(/base_url/, refusal(api_connector_ids: [ @connector.id ]))
  end

  test "another project's connector and module are not exported" do
    other = create(:project, company: @company, owner: @user)
    foreign = create(:api_connector, scope: other, name: "Foreign")
    foreign_type = create(:module_definition, scope: other, kind: "type", namespace: "local", slug: "foreign", version: 1,
                                              manifest: module_manifest("type", "foreign", "schema" => { "type" => "string" }))

    assert_match(/api connector #{foreign.id} is not in this project/, refusal(api_connector_ids: [ foreign.id ]))
    assert_match(/module definition #{foreign_type.id} is not in this project/, refusal(module_definition_ids: [ foreign_type.id ]))
  end

  test "a composite exports its agent and REST step by key, and the connector comes along" do
    agent = create(:agent, scope: @project, name: "writer")
    composite = stamp_composite({
      "kind" => "block", "namespace" => "local", "slug" => "invoice-flow", "version" => 1, "label" => "Invoice flow", "executor" => "composite",
      "ports" => { "in" => {}, "out" => { "invoice" => { "step" => "fetch", "output" => "invoice.json" } } },
      "graph" => { "steps" => [
        { "key" => "fetch", "kind" => "action", "name" => "Fetch",
          "kind_config" => { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "read", "output_name" => "invoice.json" } },
        { "key" => "write", "kind" => "agent", "name" => "Write", "agent_id" => agent.id, "depends_on" => [ "fetch" ],
          "config_item_ids" => [ @secret.id ], "instructions" => "Read {{output:fetch:invoice.json}} with {{config_item:#{@secret.id}}}" }
      ] }
    })

    result = export(module_definition_ids: [ composite.id ])

    graph = module_json(result, "modules/block/invoice-flow@1.json").dig("graph", "steps")
    assert_equal({ "target" => "rest_operation", "api_connector" => "acme", "api_operation" => "get_invoice", "effect" => "read",
                   "output_name" => "invoice.json" }, graph.first["kind_config"])
    assert_equal [ "writer", [ "ACME_TOKEN" ] ], graph.last.values_at("agent", "config_items")
    assert_equal "Read {{output:fetch:invoice.json}} with {{config_item:ACME_TOKEN}}", graph.last["instructions"]
    assert_equal [ "writer" ], result.package.definition["agents"].pluck("key")
    assert_equal [ "acme" ], result.package.api_connectors.pluck("key")
    assert_not_includes result.package.file("modules/block/invoice-flow@1.json"), "_id"
  end

  test "a composite that names a repository is refused" do
    repository = create(:repository, scope: @project)
    composite = stamp_composite({
      "kind" => "block", "namespace" => "local", "slug" => "repo-flow", "version" => 1, "label" => "Repo flow", "executor" => "composite",
      "ports" => { "in" => {}, "out" => {} },
      "graph" => { "steps" => [ { "key" => "think", "kind" => "agent", "name" => "Think", "repository_ids" => [ repository.id ] } ] }
    })

    assert_match(/repositories can't be named by a block in a package/, refusal(module_definition_ids: [ composite.id ]))
  end

  test "a step that came from a composite brings the composite along when it can" do
    composite = stamp_composite({
      "kind" => "block", "namespace" => "local", "slug" => "flow", "version" => 1, "label" => "Flow", "executor" => "composite",
      "ports" => { "in" => {}, "out" => {} },
      "graph" => { "steps" => [ { "key" => "think", "kind" => "agent", "name" => "Think" } ] }
    })
    workflow = create(:workflow, scope: @project, name: "Expanded")
    create(:step, workflow: workflow, name: "Think", position: 1, composite: { "ref" => "local/flow@1", "instance" => SecureRandom.uuid, "node" => "think" })

    exported = export(workflow_ids: [ workflow.id ])
    assert_equal %w[acme/flow@1], exported.package.modules.pluck("ref")
    assert_equal "acme/flow@1", exported.package.definition.dig("workflows", 0, "steps", 0, "composite", "ref")

    composite.update_columns(enabled: false)
    result = export(workflow_ids: [ workflow.id ])
    assert_empty result.package.modules
    assert(result.notes.any? { |note| note.include?("came from the block local/flow@1") })
  end

  test "a step from a built-in Aixle block keeps its block in a v2 package, which needs no export" do
    workflow = create(:workflow, scope: @project, name: "Waits")
    create(:step, workflow: workflow, name: "Wait", position: 1, kind: "wait", kind_config: { "delay_seconds" => 3600 },
                  composite: { "ref" => "aixle/wait-then-continue@1", "instance" => SecureRandom.uuid, "node" => "wait" })

    result = export(workflow_ids: [ workflow.id ])

    assert_equal 2, result.package.definition["format_version"]
    assert_empty result.package.modules
    assert_equal({ "ref" => "aixle/wait-then-continue@1", "instance" => "i1", "node" => "wait" }, result.package.definition.dig("workflows", 0, "steps", 0, "composite"))
    assert(result.notes.none? { |note| note.include?("not available to export") })
  end

  test "a built-in module is referenced, not exported" do
    create(:module_definition, scope: @project, kind: "block", namespace: "local", slug: "plain", version: 1,
                               manifest: module_manifest("block", "plain", "executor" => "control", "control" => "approval",
                                                                           "ports" => { "in" => { "subject" => "aixle/string@1" }, "out" => { "decision" => "aixle/string@1" } }))

    result = export(module_definition_ids: [ ModuleDefinition.find_by!(slug: "plain").id ])

    assert_equal %w[acme/plain@1], result.package.modules.pluck("ref")
    assert_equal "aixle/string@1", module_json(result, "modules/block/plain@1.json").dig("ports", "in", "subject")
  end

  test "a composite whose step links a project file is refused, and one that links a step's output exports" do
    asset = create(:asset, scope: @project, created_by: create(:user))
    graph = lambda do |token|
      [ { "key" => "fetch", "kind" => "action", "name" => "Fetch",
          "kind_config" => { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "read", "output_name" => "invoice.json" } },
        { "key" => "post", "kind" => "action", "name" => "Post", "depends_on" => [ "fetch" ],
          "kind_config" => { "target" => "rest_operation", "api_operation_id" => @operation.id, "effect" => "read",
                             "arguments" => { "u" => { "$link" => token } } } } ]
    end
    manifest = lambda do |slug, token|
      { "kind" => "block", "namespace" => "local", "slug" => slug, "version" => 1, "label" => slug, "executor" => "composite",
        "ports" => { "in" => {}, "out" => {} }, "graph" => { "steps" => graph.call(token) } }
    end
    refused = stamp_composite(manifest.call("link-asset", "{{asset:#{asset.id}}}"))
    allowed = stamp_composite(manifest.call("link-output", "{{output:fetch:invoice.json}}"))

    assert_match(/link a step's output instead/, refusal(module_definition_ids: [ refused.id ]))

    result = export(module_definition_ids: [ allowed.id ])
    assert_equal "{{output:fetch:invoice.json}}", module_json(result, "modules/block/link-output@1.json").dig("graph", "steps", 1, "kind_config", "arguments", "u", "$link")
  end
end
